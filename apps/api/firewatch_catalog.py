"""Local security master and board membership from Tencent's market directories."""

import asyncio
from datetime import date, datetime, timedelta, timezone
from hashlib import sha256
from math import isfinite
from time import monotonic
from typing import Any, Literal
import json
import logging
import re
import sqlite3

import httpx
from fastapi import APIRouter, HTTPException, Query, Request

from firewatch_regional import REGIONAL_FEEDS, REGIONAL_MARKETS, regional_directory
from firewatch_sources import CN, INDEX_SYMBOLS, MARKETS, fetch_quotes, market_for, normalize, present
from firewatch_station_history import CLOSE
from firewatch_universe import BASKETS
from firewatch_http import LOCAL_ORIGIN, body_for
from firewatch_retry import with_retry

router = APIRouter(prefix="/api/catalog")


def cn_directory_rows(db):
    return db.execute("SELECT symbol, name FROM catalog_securities WHERE market='CN'").fetchall()
log = logging.getLogger(__name__)
CENTER = "https://stockapp.finance.qq.com/mstats/"
RANK = "https://proxy.finance.qq.com/cgi/cgi-bin/rank/"
HK_RANK = "https://stock.gtimg.cn/data/hk_rank.php"
HEADERS = {"Referer": CENTER, "User-Agent": "Mozilla/5.0 FireWatch/1.0"}
BOARD_GROUPS = {"hy": "一级行业", "hy2": "二级行业", "gn": "概念", "dy": "地域"}
# These are the named lists exposed by the provider. The US lists are subsets.
STOCK_GROUPS = {
    "cn-all": ("CN", "沪深京 A 股", "hs/getBoardRankList", "aStock"),
    "hk-main": ("HK", "港股主板", "hk/getList", "main"),
    "hk-gem": ("HK", "港股创业板", HK_RANK, "gem_all"),
    "us-tech": ("US", "美股科技股", "us/getList", "tec"),
    "us-cdr": ("US", "美股中概股", "us/getList", "cdr"),
}
PROFILE_KINDS = {"market": "市场分组", "dy": "地域分组", "hy": "一级行业", "hy2": "二级行业"}
TYPE_NAMES = {"GP": "股票", "GP-A-KCB": "科创板", "GP-A-CYB": "创业板", "GP-A-BJ": "北交所",
              "GP-A-MAIN": "主板", "ETF": "ETF", "FUND": "基金", "DR": "存托凭证"}
EXCHANGES = {"sh": "上交所", "sz": "深交所", "bj": "北交所", "HK": "港交所", "OQ": "纳斯达克",
             "N": "纽交所", "A": "NYSE American", "P": "NYSE Arca", "PK": "OTC", "TSE": "东京证券交易所",
             "KRX": "韩国交易所", "SGX": "新加坡交易所"}
MAX_ROWS = 30000


# Only these expressions can enter an ORDER BY. The profile expression follows the
# first visible label in the directory's profile/board summary.
SECURITY_ORDER = {
    "name": "s.name COLLATE NOCASE",
    "code": """CASE WHEN s.market='CN' THEN substr(s.symbol,3) || '.' || substr(s.symbol,1,2)
                    ELSE s.symbol END COLLATE NOCASE""",
    "market": "s.currency",
    "profile": """(SELECT b.name FROM catalog_members m JOIN catalog_boards b ON b.id=m.board
        WHERE m.symbol=s.symbol AND b.active=1 AND b.kind IN ('market','hy','hy2','gn')
        ORDER BY CASE b.kind WHEN 'market' THEN 0 WHEN 'hy' THEN 1 WHEN 'hy2' THEN 2 ELSE 3 END,
            b.name,b.id LIMIT 1) COLLATE NOCASE""",
}
BOARD_ORDER = {"name": "name COLLATE NOCASE", "market": "b.market", "count": "CASE WHEN updated IS NOT NULL THEN count END"}


def listing_order(allowed, key, direction, fallback, tie):
    expression = allowed.get(key)
    if expression is None:
        return fallback
    direction = "DESC" if direction == "desc" else "ASC"
    return f"{expression} {direction} NULLS LAST,{tie}"


def timestamp():
    return datetime.now(timezone.utc).isoformat(timespec="microseconds")


def membership_cutoff(day):
    return datetime.combine(day, CLOSE, CN).astimezone(timezone.utc).isoformat(timespec="microseconds")


def require_closed_date(day):
    if day is not None and datetime.combine(day, CLOSE, CN) > datetime.now(CN):
        raise HTTPException(422, "请选择上海时间 15:00 已过的日期")


def catalog_symbol(value):
    symbol = normalize(value)
    if re.fullmatch(r"\d{1,5}\.HK", symbol):
        symbol = f"{int(symbol.split('.')[0]):04d}.HK"
    return symbol


def security(code, name, market, kind=""):
    if not isinstance(code, str) or not isinstance(name, str):
        raise ValueError("Malformed security")
    suffix = ""
    if market == "HK" and re.fullmatch(r"(?:hk)?\d{1,5}", code):
        candidate = code.removeprefix("hk") + ".HK"
    elif market == "US":
        match = re.fullmatch(r"us([A-Z][A-Z0-9-]{0,9})(?:\.([A-Z0-9]+))?", code)
        if not match:
            raise ValueError("Unrecognized US code")
        candidate, suffix = match.groups()
    else:
        candidate = code
    symbol = catalog_symbol(candidate)
    if market_for(symbol) != market or symbol in INDEX_SYMBOLS:
        raise ValueError("Wrong market or a benchmark")
    name = name.strip()[:120]
    if not name or name == "None":
        name = symbol
    exchange = symbol[:2] if market == "CN" else "HK" if market == "HK" else suffix or ""
    kind = kind if isinstance(kind, str) and re.fullmatch(r"[A-Za-z0-9_-]{1,40}", kind) else ""
    if market == "CN" and kind in ("", "GP"):
        kind = ("GP-A-KCB" if symbol.startswith(("sh688", "sh689")) else "GP-A-CYB" if symbol.startswith("sz30")
                else "GP-A-BJ" if exchange == "bj" else kind)
    return (symbol, name, market, MARKETS[market][1], exchange, kind, code)


async def ranked(client, endpoint, group):
    """Load all advertised pages. Reject incomplete, repeated or shifted listings."""
    size = 20 if endpoint == "hk/getList" else 100
    is_board_list = endpoint == "pt/getRank"
    mainland = endpoint == "hs/getBoardRankList"
    params = {"board_code" if mainland else "board_type": group,
              "sort_type": "marketValue" if is_board_list else "priceRatio" if mainland else "price",
              "direct": "down", "count": size}
    if mainland or endpoint == "hk/getList":
        params["_appver"] = "11.17.0"
    result, seen, total = [], set(), None
    while total is None or len(result) < total:
        offset = len(result)
        response = await client.get(RANK + endpoint, params={**params, "offset": offset}, headers=HEADERS)
        response.raise_for_status()
        payload = response.json()
        if not isinstance(payload, dict) or payload.get("code") != 0 or not isinstance(payload.get("data"), dict):
            raise ValueError("Tencent rejected the rank request")
        data = payload["data"]
        rows, reported = data.get("rank_list"), data.get("total")
        if not isinstance(rows, list) or type(reported) is not int or not 0 <= reported <= MAX_ROWS:
            raise ValueError("Malformed Tencent rank page")
        if ((total is not None and reported != total) or data.get("offset") != offset
                or len(rows) != min(size, max(0, reported - offset))):
            raise ValueError("Tencent rank changed during pagination")
        total = reported
        for row in rows:
            code = row.get("code") if isinstance(row, dict) else None
            if not isinstance(code, str) or code in seen:
                raise ValueError("Duplicate or missing Tencent rank code")
            seen.add(code)
            result.append(row)
    return result


async def tencent_candidates(client, quote_client, market, kind, sector):
    feeds = {"CN": "cn-all", "HK": "hk-main", "US": "us-tech"}
    if kind not in ("recommended", "trending") or market not in feeds:
        raise HTTPException(422, "当前市场没有接入该腾讯财经榜单")
    _, scope, endpoint, group = STOCK_GROUPS[feeds[market]]
    metric, sort, title = (("change_pct", "priceRatio", "涨幅") if kind == "recommended"
                           else ("turnover_amount", "turnover", "成交额"))
    if sector != "all":
        if market != "CN" or sector not in BASKETS:
            raise HTTPException(422, "请选择有效的 A 股板块样本")
        quotes = await fetch_quotes(quote_client, BASKETS[sector])
        latest = max((q["as_of"][:10] for q in quotes.values()), default=None)
        valid = [q for q in quotes.values() if q["as_of"][:10] == latest and q.get(metric) is not None]
        rows = [{"symbol": q["symbol"], "name": q["name"], "sector": sector, "currency": q["currency"],
                 "quote": present(q)} for q in sorted(valid, key=lambda q: (-q[metric], q["symbol"]))]
        scope = sector + "样本"
    else:
        params = {"board_code" if market == "CN" else "board_type": group, "sort_type": sort,
                  "direct": "down", "offset": 0, "count": 20, "_appver": "11.17.0"}
        response = await client.get(RANK + endpoint, params=params, headers=HEADERS)
        response.raise_for_status()
        payload = response.json()
        if not isinstance(payload, dict) or payload.get("code") != 0:
            raise ValueError("Tencent rank unavailable")
        data = payload.get("data")
        if not isinstance(data, dict) or not isinstance(data.get("rank_list"), list):
            raise ValueError("Malformed Tencent rank")
        rows = []
        for item in data["rank_list"][:20]:
            symbol, name, _, currency, *_ = security(item["code"], item["name"], market)
            quote = {"currency": currency, "stale": True}
            for key, field, factor in [
                ("price", "zxj", 1), ("change_pct", "zdf", 1), ("turnover_pct", "hsl", 1),
                ("turnover_amount", "turnover", 10000 if market == "CN" else 1),
                ("volume", "volume", 100 if market == "CN" else 1), ("amplitude_pct", "zf", 1),
                ("relative_volume", "lb", 1), ("pe", "pe_ttm", 1), ("pb", "pn", 1),
                ("market_cap", "zsz", 1e8), ("float_cap", "ltsz", 1e8)
            ]:
                try:
                    value = float(item[field]) * factor
                except (KeyError, TypeError, ValueError):
                    continue
                if isfinite(value):
                    quote[key] = value
            if metric in quote:
                rows.append({"symbol": symbol, "name": name, "currency": currency, "quote": quote})
    return {"rows": rows, "scope": scope, "ranking": title, "source": "腾讯财经", "fetched_at": timestamp()}


async def hk_ranked(client, group):
    page, total, rows, seen = 0, None, [], set()
    while total is None or len(rows) < total:
        response = await client.get(HK_RANK, params={"board": group, "metric": "price", "pageSize": 100,
                                    "reqPage": page + 1, "order": "desc", "var_name": "list_data"}, headers=HEADERS)
        response.raise_for_status()
        raw = response.text.strip()
        if not raw.startswith("list_data="):
            raise ValueError("Malformed Hong Kong rank")
        payload = json.loads(raw.removeprefix("list_data=").removesuffix(";"))
        data = payload.get("data") if isinstance(payload, dict) and payload.get("code") == 0 else None
        if not isinstance(data, dict):
            raise ValueError("Tencent rejected the Hong Kong rank")
        reported, records = data.get("stock_count"), data.get("page_data")
        if (type(reported) is not int or not 0 <= reported <= MAX_ROWS or data.get("page") != page
                or total is not None and reported != total or not isinstance(records, list)
                or len(records) != min(100, max(0, reported - len(rows)))):
            raise ValueError("Hong Kong rank changed during pagination")
        total = reported
        for item in records:
            fields = item.split("~", 2) if isinstance(item, str) else []
            if len(fields) < 2 or fields[0] in seen:
                raise ValueError("Duplicate or invalid Hong Kong record")
            seen.add(fields[0])
            rows.append({"code": fields[0], "name": fields[1], "stock_type": "GP"})
        page += 1
    return rows


class CatalogStore:
    def __init__(self, db):
        self.db = db
        db.executescript("""
            CREATE TABLE IF NOT EXISTS catalog_securities (
                symbol TEXT PRIMARY KEY, name TEXT NOT NULL, market TEXT NOT NULL, currency TEXT NOT NULL,
                exchange TEXT NOT NULL, instrument TEXT NOT NULL, source_code TEXT NOT NULL, updated TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS catalog_security_market ON catalog_securities(market, symbol);
            CREATE TABLE IF NOT EXISTS catalog_boards (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, market TEXT NOT NULL, kind TEXT NOT NULL,
                active INTEGER NOT NULL DEFAULT 1, expected INTEGER, listed TEXT NOT NULL, updated TEXT
            );
            CREATE INDEX IF NOT EXISTS catalog_board_kind ON catalog_boards(market, kind, active);
            CREATE TABLE IF NOT EXISTS catalog_members (
                board TEXT NOT NULL REFERENCES catalog_boards(id),
                symbol TEXT NOT NULL REFERENCES catalog_securities(symbol), PRIMARY KEY(board, symbol)
            );
            CREATE INDEX IF NOT EXISTS catalog_members_symbol ON catalog_members(symbol, board);
            CREATE TABLE IF NOT EXISTS catalog_coverage (
                id TEXT PRIMARY KEY, total INTEGER, count INTEGER, updated TEXT, attempted TEXT, error TEXT
            );
            CREATE TABLE IF NOT EXISTS catalog_concept_lists (
                hash TEXT PRIMARY KEY, count INTEGER NOT NULL, symbols TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS catalog_concept_history (
                board TEXT NOT NULL REFERENCES catalog_boards(id), observed TEXT NOT NULL,
                name TEXT NOT NULL, list_hash TEXT REFERENCES catalog_concept_lists(hash),
                PRIMARY KEY(board, observed)
            );
        """)
        # Older databases kept only the most recent membership and its successful fetch time.
        with db:
            for board in db.execute("""
                SELECT b.id,b.name,b.updated FROM catalog_boards b JOIN catalog_coverage c ON c.id=b.id
                WHERE b.market='CN' AND b.kind='gn' AND b.active=1 AND b.listed<=b.updated
                AND b.updated=c.updated AND b.expected=c.total AND c.total=c.count
                AND NOT EXISTS (SELECT 1 FROM catalog_concept_history h WHERE h.board=b.id)
                AND c.count=(SELECT COUNT(*) FROM catalog_members WHERE board=b.id)
            """).fetchall():
                symbols = [row[0] for row in db.execute("SELECT symbol FROM catalog_members WHERE board=?", (board["id"],))]
                self._archive_concept(board["id"], board["name"], board["updated"], symbols)

    def _archive_concept(self, board, name, stamp, symbols):
        key = None  # A null list records removal from a successfully fetched concept directory.
        if symbols is not None:
            payload = json.dumps(sorted(symbols), separators=(",", ":"))
            key = sha256(payload.encode()).hexdigest()
            self.db.execute("INSERT OR IGNORE INTO catalog_concept_lists VALUES(?,?,?)", (key, len(symbols), payload))
        observed = datetime.fromisoformat(stamp).astimezone(timezone.utc).isoformat(timespec="microseconds")
        self.db.execute("INSERT INTO catalog_concept_history VALUES(?,?,?,?) "
                        "ON CONFLICT(board,observed) DO UPDATE SET name=excluded.name,list_hash=excluded.list_hash",
                        (board, observed, name, key))

    def _securities(self, rows, stamp):
        self.db.executemany("""
            INSERT INTO catalog_securities VALUES (?,?,?,?,?,?,?,?)
            ON CONFLICT(symbol) DO UPDATE SET
                name=CASE WHEN excluded.name=excluded.symbol THEN catalog_securities.name ELSE excluded.name END,
                currency=excluded.currency,
                exchange=COALESCE(NULLIF(excluded.exchange,''),catalog_securities.exchange),
                instrument=CASE WHEN excluded.instrument IN ('','GP') AND catalog_securities.instrument!=''
                    THEN catalog_securities.instrument ELSE excluded.instrument END,
                source_code=CASE WHEN catalog_securities.exchange!='' AND excluded.exchange=''
                    THEN catalog_securities.source_code ELSE excluded.source_code END, updated=excluded.updated
        """, [(*row, stamp) for row in rows])

    def replace_directory(self, kind, rows):
        if not rows:
            raise ValueError("No boards returned")
        prepared = []
        for row in rows:
            code, name = row.get("code"), row.get("name")
            if not isinstance(code, str) or not re.fullmatch(r"pt[A-Za-z0-9]{6,16}", code) or not isinstance(name, str) or not name.strip():
                raise ValueError("Malformed Tencent board")
            count = re.fullmatch(r"\d+/(\d+)", str(row.get("zgb", "")))
            prepared.append((code, name.strip()[:120], int(count[1]) if count else None))
        stamp = timestamp()
        with self.db:
            if kind == "gn":
                listed = {row[0] for row in prepared}
                for previous in self.db.execute("SELECT id,name,active FROM catalog_boards WHERE market='CN' AND kind='gn'").fetchall():
                    if previous["active"] and previous["id"] not in listed:
                        self._archive_concept(previous["id"], previous["name"], stamp, None)
                    elif not previous["active"] and previous["id"] in listed:
                        self.db.execute("DELETE FROM catalog_members WHERE board=?", (previous["id"],))
                        self.db.execute("UPDATE catalog_boards SET updated=NULL WHERE id=?", (previous["id"],))
            self.db.execute("UPDATE catalog_boards SET active=0 WHERE market='CN' AND kind=?", (kind,))
            self.db.executemany("""
                INSERT INTO catalog_boards(id,name,market,kind,expected,listed) VALUES (?,?,'CN',?,?,?)
                ON CONFLICT(id) DO UPDATE SET name=excluded.name, active=1, expected=excluded.expected, listed=excluded.listed
            """, [(code, name, kind, count, stamp) for code, name, count in prepared])
            self._record(kind, len(rows), len(prepared), stamp)

    def replace_members(self, board, raw, market, label=None):
        rows, failures = {}, 0
        for item in raw:
            try:
                row = security(item.get("code"), item.get("name"), market, item.get("stock_type", ""))
            except (ValueError, AttributeError):
                failures += 1
                continue
            rows[row[0]] = row
        if raw and not rows:
            raise ValueError("No usable securities returned")
        stamp = timestamp()
        with self.db:
            if label is not None:
                self.db.execute("""
                    INSERT INTO catalog_boards(id,name,market,kind,expected,listed) VALUES (?,?,?,'market',?,?)
                    ON CONFLICT(id) DO UPDATE SET expected=excluded.expected, listed=excluded.listed
                """, (board, label, market, len(raw), stamp))
            self._securities(rows.values(), stamp)
            self.db.execute("DELETE FROM catalog_members WHERE board=?", (board,))
            self.db.executemany("INSERT INTO catalog_members VALUES (?,?)", [(board, symbol) for symbol in rows])
            self.db.execute("UPDATE catalog_boards SET updated=?, expected=? WHERE id=?", (stamp, len(raw), board))
            self._record(board, len(raw), len(rows), stamp, "部分代码未收录" if failures or len(rows) != len(raw) else None)
            if market == "CN" and label is None and len(rows) == len(raw):
                concept = self.db.execute("SELECT name FROM catalog_boards WHERE id=? AND active=1 AND kind='gn' AND market='CN'",
                                          (board,)).fetchone()
                if concept:
                    self._archive_concept(board, concept["name"], stamp, rows)

    def _record(self, key, total, count, stamp, error=None):
        self.db.execute("""
            INSERT INTO catalog_coverage VALUES (?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET total=excluded.total,count=excluded.count,updated=excluded.updated,
                attempted=excluded.attempted,error=excluded.error
        """, (key, total, count, stamp, stamp, error))

    def fail(self, key, message):
        with self.db:
            self.db.execute("""
                INSERT INTO catalog_coverage(id,attempted,error) VALUES (?,?,?)
                ON CONFLICT(id) DO UPDATE SET attempted=excluded.attempted,error=excluded.error
            """, (key, timestamp(), message))

    def save_lookup(self, row):
        with self.db:
            self._securities([row], timestamp())

    def replace_reference(self, feed, market, securities):
        stamp = timestamp()
        boards, members = {}, []
        for row, profile in securities:
            for kind, names in profile.items():
                for name in names:
                    key = f"{feed}:{kind}:{sha256(name.encode()).hexdigest()[:24]}"
                    boards[key] = (name, kind)
                    members.append((key, row[0]))
        with self.db:
            self._securities((row for row, _ in securities), stamp)
            self.db.execute("UPDATE catalog_boards SET active=0 WHERE id LIKE ?", (feed + ":%",))
            self.db.execute("DELETE FROM catalog_members WHERE board LIKE ?", (feed + ":%",))
            self.db.executemany("""INSERT INTO catalog_boards(id,name,market,kind,listed,updated) VALUES (?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET active=1, listed=excluded.listed, updated=excluded.updated""",
                [(key, name, market, kind, stamp, stamp) for key, (name, kind) in boards.items()])
            self.db.executemany("INSERT INTO catalog_members VALUES (?,?)", members)
            self._record(feed, len(securities), len(securities), stamp)

    def pending_boards(self, stamp):
        return self.db.execute("""
            SELECT id,expected,updated FROM catalog_boards
            WHERE market='CN' AND kind!='market' AND active=1
            ORDER BY COALESCE(updated,'') < ? DESC, kind!='hy', kind!='hy2', kind!='dy', name
        """, (stamp,)).fetchall()

    def last_sync(self):
        return self.db.execute("SELECT attempted FROM catalog_coverage WHERE id='refresh'").fetchone()

    def mark_sync(self, stamp):
        with self.db:
            self._record("refresh", None, None, stamp)

    def status(self):
        feeds = {row["id"]: dict(row) for row in self.db.execute("SELECT * FROM catalog_coverage")}
        titles = {**BOARD_GROUPS, **{k: v[1] for k, v in STOCK_GROUPS.items()}, **{k: v[1] for k, v in REGIONAL_FEEDS.items()}}
        coverage = [{"id": key, "label": title, "source": REGIONAL_FEEDS[key][2] if key in REGIONAL_FEEDS else CENTER,
                     **{field: feeds.get(key, {}).get(field)
                     for field in ("total", "count", "updated", "attempted", "error")}}
                    for key, title in titles.items()]
        boards = self.db.execute("""
            SELECT COUNT(*) AS total, COUNT(b.updated) AS synced, COUNT(c.error) AS errors FROM catalog_boards b
            LEFT JOIN catalog_coverage c ON b.id=c.id WHERE b.active=1 AND b.kind='gn'
        """).fetchone()
        markets = {**dict.fromkeys(MARKETS, 0), **{row["market"]: row["count"] for row in self.db.execute(
            "SELECT market, COUNT(*) AS count FROM catalog_securities GROUP BY market")}}
        return {"feeds": coverage, "boards": dict(boards), "markets": markets}

    def boards(self, market, kind, query, offset, limit, as_of=None, *, sort="", direction="asc"):
        args = {"market": market, "kind": kind, "q": query, "offset": offset, "limit": limit}
        if as_of is not None:
            history_columns = {**BOARD_ORDER, "name": "h.name COLLATE NOCASE", "count": "l.count"}
            order = listing_order(history_columns, sort, direction, "h.name,b.id", "b.id")
            args["cutoff"] = membership_cutoff(as_of)
            source = """FROM catalog_boards b JOIN catalog_concept_history h ON h.board=b.id
                AND h.observed=(SELECT observed FROM catalog_concept_history WHERE board=b.id AND observed<=:cutoff
                                ORDER BY observed DESC LIMIT 1)
                JOIN catalog_concept_lists l ON l.hash=h.list_hash
                WHERE b.market='CN' AND b.kind='gn' AND (:market='' OR b.market=:market) AND (:kind='' OR b.kind=:kind)
                AND (:q='' OR instr(lower(h.name),lower(:q))>0 OR instr(lower(b.id),lower(:q))>0)"""
            total = self.db.execute("SELECT COUNT(*) " + source, args).fetchone()[0]
            rows = self.db.execute("SELECT b.id,h.name,b.market,b.kind,l.count AS expected,l.count,h.observed AS updated "
                                   + source + f" ORDER BY {order} LIMIT :limit OFFSET :offset", args)
            result = {"total": total, "rows": [dict(row) for row in rows], "as_of": str(as_of)}
            if not total and market in ("CN", "") and kind in ("gn", ""):
                first = self.db.execute("""SELECT MIN(observed) FROM catalog_concept_history WHERE list_hash IS NOT NULL
                    AND (:q='' OR instr(lower(name),lower(:q))>0 OR instr(lower(board),lower(:q))>0)""", args).fetchone()[0]
                if first and first > args["cutoff"]:
                    result["first_observed"] = first
            return result
        predicate = """b.active=1 AND b.kind='gn' AND (:market='' OR b.market=:market) AND (:kind='' OR b.kind=:kind)
            AND (:q='' OR instr(lower(b.name), lower(:q))>0 OR instr(lower(b.id), lower(:q))>0)"""
        order = listing_order(BOARD_ORDER, sort, direction, "b.name,b.id", "b.id")
        total = self.db.execute("SELECT COUNT(*) FROM catalog_boards b WHERE " + predicate, args).fetchone()[0]
        rows = self.db.execute(f"""
            SELECT * FROM (
                SELECT id,name,market,kind,expected,updated,
                    (SELECT COUNT(*) FROM catalog_members m WHERE m.board=b.id) AS count
                FROM catalog_boards b WHERE {predicate}
            ) b ORDER BY {order} LIMIT :limit OFFSET :offset
        """, args)
        return {"total": total, "rows": [dict(row) for row in rows]}

    def _concept_observation(self, board, day):
        row = self.db.execute("""SELECT h.name,h.observed,h.list_hash,l.count FROM catalog_concept_history h
            LEFT JOIN catalog_concept_lists l ON l.hash=h.list_hash WHERE h.board=? AND h.observed<=?
            ORDER BY h.observed DESC LIMIT 1""", (board, membership_cutoff(day))).fetchone()
        if row is None:
            first = self.db.execute("SELECT MIN(observed) FROM catalog_concept_history WHERE board=?", (board,)).fetchone()[0]
            if first is None:
                raise HTTPException(404, "本地尚无该 A 股概念的成分归档")
            since = datetime.fromisoformat(first).astimezone(CN).strftime("%Y-%m-%d %H:%M")
            raise HTTPException(409, f"{day} 收盘前没有该概念的成分记录，最早归档于 {since}（上海时间）")
        return row

    def _archived_symbols(self, row, limit):
        if row["list_hash"] is None:
            return []
        if row["count"] > limit:
            raise HTTPException(422, f"「{row['name']}」该期有 {row['count']} 只成分股，超过 {limit} 只。可手工选择固定样本。")
        payload = self.db.execute("SELECT symbols FROM catalog_concept_lists WHERE hash=?", (row["list_hash"],)).fetchone()
        return json.loads(payload[0])

    def concept_timeline(self, board, sessions, limit):
        changes, symbols, previous = [], set(), None
        for day in sessions:
            row = self._concept_observation(board, date.fromisoformat(day))
            key = (row["name"], row["list_hash"])
            if key == previous:
                continue
            members = self._archived_symbols(row, limit)
            symbols.update(members)
            if len(symbols) > limit:
                raise HTTPException(422, f"「{row['name']}」区间内累计成分超过 {limit} 只。可缩短区间或手工选择固定样本。")
            observed = datetime.fromisoformat(row["observed"]).astimezone(CN)
            changes.append({"date": day, "name": row["name"], "observed_at": observed.isoformat(),
                            "listed": row["list_hash"] is not None, "symbols": members})
            previous = key
        first = changes[0]
        return {"catalog_board": board, "name": first["name"], "as_of": first["observed_at"][:10],
                "symbols": sorted(symbols), "membership": changes}

    def concept_members(self, board, limit, as_of=None):
        if as_of is not None:
            row = self._concept_observation(board, as_of)
            if row["list_hash"] is None:
                raise HTTPException(409, f"{as_of} 收盘时该概念已退出腾讯目录")
            symbols = self._archived_symbols(row, limit)
            if not symbols:
                raise HTTPException(409, f"{as_of} 收盘时该概念没有成分股")
            observed = datetime.fromisoformat(row["observed"]).astimezone(CN)
            return {"name": row["name"], "as_of": str(observed.date()), "observed_at": observed.isoformat(), "symbols": symbols}
        rows = self.db.execute("""
            SELECT b.name,b.updated,b.expected,c.total AS fetched,c.count AS stored,m.symbol,COUNT(m.symbol) OVER () AS total
            FROM catalog_boards b LEFT JOIN catalog_members m ON m.board=b.id
            LEFT JOIN catalog_coverage c ON c.id=b.id AND c.updated=b.updated
            WHERE b.id=? AND b.active=1 AND b.kind='gn' AND b.market='CN'
            ORDER BY m.symbol LIMIT ?
        """, (board, limit)).fetchall()
        if not rows:
            raise HTTPException(404, "本地目录未收录该 A 股概念板块")
        first = rows[0]
        if not first["total"] or not (first["total"] == first["expected"] == first["fetched"] == first["stored"]):
            raise HTTPException(409, "板块成分尚未完整同步")
        if first["total"] > limit:
            raise HTTPException(422, f"该板块共有 {first['total']} 只成分股，超过 {limit} 只。可在回测页手工选择样本。")
        observed = datetime.fromisoformat(first["updated"]).astimezone(CN)
        return {"name": first["name"], "as_of": str(observed.date()), "observed_at": observed.isoformat(),
                "symbols": [row["symbol"] for row in rows]}

    def industry_membership(self, symbols, kind="hy"):
        """Map each symbol to its active board of the given kind (one primary industry per stock)."""
        result = {}
        ordered = list(dict.fromkeys(symbols))
        for start in range(0, len(ordered), 500):
            part = ordered[start:start + 500]
            marks = ",".join("?" for _ in part)
            rows = self.db.execute(
                f"SELECT m.symbol, b.id AS board_id, b.name FROM catalog_members m "
                f"JOIN catalog_boards b ON b.id=m.board "
                f"WHERE b.active=1 AND b.kind=? AND m.symbol IN ({marks}) ORDER BY b.id",
                (kind, *part)).fetchall()
            for row in rows:
                result.setdefault(row["symbol"], {"board_id": row["board_id"], "name": row["name"]})
        return result

    def board_members_page(self, board_id, offset, limit):
        """Return (board metadata dict or None, member count, page rows) for any active board kind."""
        board = self.db.execute(
            "SELECT id, name, kind, market FROM catalog_boards WHERE id=? AND active=1", (board_id,)).fetchone()
        if board is None:
            board = self.db.execute(
                "SELECT id, name, kind, market FROM catalog_boards WHERE name=? AND active=1 ORDER BY id LIMIT 1",
                (board_id,)).fetchone()
            if board is not None:
                board_id = board["id"]
        if board is None:
            return None, 0, []
        total = self.db.execute("SELECT COUNT(*) FROM catalog_members WHERE board=?", (board_id,)).fetchone()[0]
        rows = self.db.execute(
            "SELECT m.symbol, s.name FROM catalog_members m JOIN catalog_securities s ON s.symbol=m.symbol "
            "WHERE m.board=? ORDER BY m.symbol LIMIT ? OFFSET ?", (board_id, limit, offset)).fetchall()
        return dict(board), total, [dict(row) for row in rows]

    def board_ids_by_name(self, names, kind=None):
        """Map board display names to canonical local board ids (prefer matching kind, then hy, then gn)."""
        ordered = list(dict.fromkeys(n for n in names if isinstance(n, str) and n))
        if not ordered:
            return {}
        priority = ("hy", "hy2", "gn", "dy")
        result = {}
        for start in range(0, len(ordered), 500):
            part = ordered[start:start + 500]
            marks = ",".join("?" for _ in part)
            rows = self.db.execute(
                f"SELECT id, name, kind FROM catalog_boards WHERE market='CN' AND active=1 AND name IN ({marks})",
                tuple(part)).fetchall()
            best = {}
            for row in rows:
                k_rank = 0 if (kind and row["kind"] == kind) else (1 if row["kind"] in priority else 2)
                current = best.get(row["name"])
                if current is None or (k_rank, priority.index(row["kind"]) if row["kind"] in priority else 9, row["id"]) < current[0]:
                    best[row["name"]] = ((k_rank, priority.index(row["kind"]) if row["kind"] in priority else 9, row["id"]), row["id"])
            for name, (_, board_id) in best.items():
                result[name] = board_id
        return result

    def active_boards(self, kind, limit=200):
        """Return active CN boards of a kind as [{id, name, kind}] for local compute fallbacks."""
        rows = self.db.execute(
            "SELECT id, name, kind FROM catalog_boards WHERE market='CN' AND active=1 AND kind=? "
            "ORDER BY name LIMIT ?", (kind, min(max(limit, 1), 2000))).fetchall()
        return [dict(r) for r in rows]

    def local_etf_securities(self, limit=2000):
        """Return locally catalogued mainland exchange-traded funds ({symbol, name})."""
        rows = self.db.execute(
            "SELECT symbol, name FROM catalog_securities WHERE market='CN' AND "
            "(symbol LIKE 'sh5%' OR symbol LIKE 'sz15%' OR symbol LIKE 'sz16%') "
            "ORDER BY symbol LIMIT ?", (min(max(limit, 1), 20000),)).fetchall()
        return [dict(r) for r in rows]

    def securities(self, market, board, query, offset, limit, tag="", concept="", *, sort="", direction="asc"):
        try:
            exact = catalog_symbol(query) if query else ""
        except ValueError:
            exact = ""
        args = {"market": market, "board": board, "q": query, "exact": exact, "tag": tag,
                "concept": concept, "limit": limit, "offset": offset}
        predicate = """(:market='' OR s.market=:market)
            AND (:board='' OR EXISTS(SELECT 1 FROM catalog_members m JOIN catalog_boards b ON m.board=b.id
                WHERE m.symbol=s.symbol AND m.board=:board AND b.active=1 AND b.kind='gn'))
            AND (:concept='' OR s.symbol IN (SELECT m.symbol FROM catalog_boards b JOIN catalog_members m ON m.board=b.id
                WHERE (:market='' OR b.market=:market) AND b.kind='gn' AND b.active=1 AND instr(lower(b.name),lower(:concept))>0))
            AND (:tag='' OR s.currency=:tag OR s.exchange=:tag OR s.instrument=:tag)
            AND (:q='' OR s.symbol=:exact OR instr(lower(s.symbol),lower(:q))>0 OR instr(lower(s.name),lower(:q))>0
                OR instr(lower(s.source_code),lower(:q))>0)"""
        order = listing_order(SECURITY_ORDER, sort, direction,
                              "CASE WHEN s.symbol=:exact THEN 0 ELSE 1 END,s.market,s.symbol", "s.market,s.symbol")
        total = self.db.execute("SELECT COUNT(*) FROM catalog_securities s WHERE " + predicate, args).fetchone()[0]
        rows = [dict(row) for row in self.db.execute(f"""
            SELECT * FROM catalog_securities s WHERE {predicate}
            ORDER BY {order} LIMIT :limit OFFSET :offset
        """, args)]
        self._decorate(rows)
        return {"total": total, "rows": rows}

    def get_security(self, symbol):
        row = self.db.execute("SELECT * FROM catalog_securities WHERE symbol=?", (symbol,)).fetchone()
        if not row:
            return None
        result = dict(row)
        self._decorate([result])
        return result

    def _decorate(self, rows):
        if not rows:
            return
        symbols = {row["symbol"]: row for row in rows}
        for row in rows:
            region, _ = MARKETS[row["market"]]
            currency = row["currency"]
            row["tags"] = list(dict.fromkeys(filter(None, (region, currency, EXCHANGES.get(row["exchange"], row["exchange"]),
                                                             TYPE_NAMES.get(row["instrument"], row["instrument"])))))
            row["boards"] = []
            row["profile"] = {kind: [] for kind in PROFILE_KINDS}
        placeholders = ",".join("?" for _ in symbols)
        for row in self.db.execute(f"""
            SELECT m.symbol,b.id,b.name,b.kind,b.market FROM catalog_members m JOIN catalog_boards b ON b.id=m.board
            WHERE b.active=1 AND m.symbol IN ({placeholders})
            ORDER BY b.kind='gn', b.kind='dy', b.name
        """, tuple(symbols)):
            item = dict(row)
            symbol = item.pop("symbol")
            record = symbols[symbol]
            if item["kind"] == "gn":
                record["boards"].append(item)
            elif item["kind"] in PROFILE_KINDS and item["name"] not in record["profile"][item["kind"]]:
                record["profile"][item["kind"]].append(item["name"])


class CatalogSync:
    def __init__(self, store, client, quote_client, auto, market_research=None):
        self.store = store
        self.client = client
        self.quote_client = quote_client
        self.market_research = market_research
        self.candidate_cache = {}
        self.auto = auto
        self.event = asyncio.Event()
        self.running = False
        saved = store.last_sync()
        self.attempted = saved["attempted"] if saved else None
        self.processed = 0
        self.queued = 0

    def status(self):
        return {**self.store.status(), "running": self.running, "requested": self.event.is_set(),
                "processed": self.processed, "queued": self.queued, "attempted": self.attempted, "source_url": CENTER}

    async def refresh(self):
        async def retry(loader, *args):
            async def op():
                return await loader(self.client, *args)

            return await with_retry(op, attempts=3, delay=0.5, backoff="linear",
                                    retry_on=(httpx.HTTPError, ValueError))

        for feed, (market, _, _) in REGIONAL_FEEDS.items():
            try:
                self.store.replace_reference(feed, market, await retry(regional_directory, feed))
            except (httpx.HTTPError, ValueError):
                self.store.fail(feed, "名录获取失败，保留上次同步结果")
        for kind in BOARD_GROUPS:
            try:
                self.store.replace_directory(kind, await retry(ranked, "pt/getRank", kind))
            except (httpx.HTTPError, ValueError) as exc:
                log.warning("Tencent board directory %s failed: %s", kind, exc)
                self.store.fail(kind, "目录获取失败，保留上次同步结果")
        for board, (market, label, endpoint, group) in STOCK_GROUPS.items():
            try:
                rows = await (retry(hk_ranked, group) if endpoint == HK_RANK else retry(ranked, endpoint, group))
                if not rows:
                    raise ValueError("Empty security list")
                self.store.replace_members(board, rows, market, label)
            except (httpx.HTTPError, ValueError):
                self.store.fail(board, "名录获取失败，保留上次同步结果")
        # Limit concurrent requests and commit each complete board separately.
        boards = self.store.pending_boards((datetime.now(timezone.utc) - timedelta(days=1)).isoformat())
        self.queued = len(boards)

        async def fetch(board):
            key = board["id"]
            try:
                rows = await ranked(self.client, "hs/getBoardRankList", key)
                if not rows and board["expected"] != 0:
                    raise ValueError("Empty constituents")
                self.store.replace_members(key, rows, "CN")
                return True
            except (httpx.HTTPError, ValueError):
                self.store.fail(key, "成分股获取失败，保留上次同步结果")
                return False
            finally:
                self.processed += 1

        failures = 0
        for index in range(0, len(boards), 4):
            batch = await asyncio.gather(*(fetch(board) for board in boards[index:index + 4]))
            failures = 0 if any(batch) else failures + len(batch)
            if failures >= 16:
                log.warning("Tencent board synchronization paused after consecutive failed feeds")
                break
            await asyncio.sleep(0.08)

    async def run(self):
        delay = self.auto_delay(initial=True)
        while True:
            try:
                await asyncio.wait_for(self.event.wait(), delay)
            except TimeoutError:
                pass
            self.event.clear()
            self.running = True
            self.processed = self.queued = 0
            self.attempted = timestamp()
            try:
                await self.refresh()
                self.store.mark_sync(self.attempted)
            except (sqlite3.Error, ValueError):
                log.exception("Tencent security catalog refresh failed")
            finally:
                self.running = False
            delay = self.auto_delay()

    def auto_delay(self, initial=False):
        if not self.auto:
            return None
        if not self.attempted:
            return 2
        status = self.store.status()
        if initial and any(item["id"] in REGIONAL_FEEDS and not item["attempted"] for item in status["feeds"]):
            return 2
        incomplete = any(not item["updated"] or item["error"] for item in status["feeds"])
        boards = status["boards"]
        period = 3600 if incomplete or boards["synced"] < boards["total"] or boards["errors"] else 86400
        elapsed = (datetime.now(timezone.utc) - datetime.fromisoformat(self.attempted)).total_seconds()
        return max(2, period - elapsed) if initial else period

    async def lookup(self, symbol):
        saved = self.store.get_security(symbol)
        if saved:
            return saved
        market = market_for(symbol)
        try:
            info = (await fetch_quotes(self.quote_client, [symbol])).get(symbol)
            if not info and market in REGIONAL_MARKETS and self.market_research is not None:
                info = await self.market_research.regional_snapshot(symbol)
        except (ValueError, httpx.HTTPError) as exc:
            raise HTTPException(502, "行情查询暂不可用") from exc
        if not info:
            raise HTTPException(404, "数据源未返回该证券")
        if market in REGIONAL_MARKETS:
            self.store.save_lookup((symbol, info["name"][:120], market, info["quote_currency"],
                                    {"JP": "TSE", "KR": "KRX", "SG": "SGX"}[market], "GP", symbol))
            return self.store.get_security(symbol)
        if market == "US":
            code = "us" + symbol
        elif market == "HK":
            code = "hk" + symbol.split(".")[0].zfill(5)
        else:
            code = symbol
        self.store.save_lookup(security(code, info["name"], market))
        return self.store.get_security(symbol)


def local_mutation(request):
    origin = request.headers.get("origin")
    if origin and not LOCAL_ORIGIN.fullmatch(origin):
        raise HTTPException(403, "仅接受本地工作台的证券目录请求")


@router.get("/status", response_model=dict[str, Any])
def catalog_status(request: Request):
    return request.app.state.catalog_sync.status()


@router.get("/candidates", response_model=dict[str, Any])
async def catalog_candidates(request: Request, market: str, kind: str, sector: str = "all"):
    sync = request.app.state.catalog_sync
    key = (market, kind, sector)
    cached = sync.candidate_cache.get(key)
    if cached and monotonic() - cached[0] < 60:
        return cached[1]
    try:
        data = await tencent_candidates(sync.client, sync.quote_client, market, kind, sector)
    except (httpx.HTTPError, ValueError, KeyError, TypeError) as exc:
        raise HTTPException(502, "腾讯财经榜单暂时无法获取") from exc
    sync.candidate_cache[key] = (monotonic(), data)
    return data


@router.get("/boards", response_model=dict[str, Any])
def catalog_boards(request: Request, market: str = "", kind: str = "", q: str = Query("", max_length=80),
                          offset: int = Query(0, ge=0, le=MAX_ROWS), limit: int = Query(30, ge=1, le=60),
                          as_of: date | None = None, session_start: date | None = None,
                          sort: Literal["", "name", "market", "count"] = "", direction: Literal["asc", "desc"] = "asc"):
    if session_start is not None:
        if as_of is not None:
            raise HTTPException(422, "请选择目录日期或回测开始日期中的一个")
        calendar = request.app.state.station_history.calendar
        first = calendar.upcoming(datetime.combine(session_start, CLOSE, CN), CLOSE, inclusive=True)
        if first is None:
            raise HTTPException(422, "指定日期缺少已核验的 A 股交易日历")
        as_of = first.date()
    require_closed_date(as_of)
    return request.app.state.catalog_sync.store.boards(market, kind, q.strip(), offset, limit, as_of, sort=sort, direction=direction)


@router.get("/boards/{board}/members", response_model=dict[str, Any])
def catalog_concept_members(request: Request, board: str, limit: int = Query(100, ge=1, le=100), as_of: date | None = None):
    require_closed_date(as_of)
    return request.app.state.catalog_sync.store.concept_members(board, limit, as_of)


@router.get("/securities", response_model=dict[str, Any])
def catalog_securities(request: Request, market: str = "", board: str = Query("", max_length=80),
                              concept: str = Query("", max_length=80), tag: str = Query("", max_length=48),
                              q: str = Query("", max_length=80),
                              offset: int = Query(0, ge=0, le=MAX_ROWS), limit: int = Query(30, ge=1, le=60),
                              sort: Literal["", "name", "code", "market", "profile"] = "", direction: Literal["asc", "desc"] = "asc"):
    return request.app.state.catalog_sync.store.securities(
        market, board, q.strip(), offset, limit, tag, concept.strip(), sort=sort, direction=direction)


@router.get("/securities/{symbol}", response_model=dict[str, Any])
def catalog_security(request: Request, symbol: str):
    try:
        row = request.app.state.catalog_sync.store.get_security(catalog_symbol(symbol))
    except ValueError:
        row = None
    if not row:
        raise HTTPException(404, "证券尚未收录")
    return row


@router.post("/sync", status_code=202, response_model=dict[str, Any])
async def catalog_sync(request: Request):
    local_mutation(request)
    await body_for(request, "同步请求")
    sync = request.app.state.catalog_sync
    recent = sync.attempted and datetime.now(timezone.utc) - datetime.fromisoformat(sync.attempted) < timedelta(minutes=2)
    if not sync.running and not recent:
        sync.event.set()
    return sync.status()


@router.post("/lookup", response_model=dict[str, Any])
async def catalog_lookup(request: Request):
    local_mutation(request)
    payload = await body_for(request, "证券查询")
    try:
        symbol = catalog_symbol(payload.get("symbol"))
    except ValueError as exc:
        raise HTTPException(422, "请输入有效证券代码，例如 0700.HK、7203.T、005930.KS 或 D05.SI") from exc
    if symbol in INDEX_SYMBOLS:
        raise HTTPException(422, "该代码是指数")
    return await request.app.state.catalog_sync.lookup(symbol)
