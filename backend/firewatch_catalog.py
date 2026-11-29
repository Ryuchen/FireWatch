"""Local security master and board membership from Tencent's market directories."""

import asyncio
from datetime import datetime, timedelta, timezone
from hashlib import sha256
import json
import logging
import re
import sqlite3

import httpx
from fastapi import APIRouter, HTTPException, Query, Request

from firewatch_regional import REGIONAL_FEEDS, REGIONAL_MARKETS, regional_directory
from firewatch_sources import INDEX_SYMBOLS, MARKETS, fetch_quotes, market_for, normalize
from firewatch_tracking import ORIGIN, body_for

router = APIRouter(prefix="/api/universe")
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


def timestamp():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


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
        """)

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

    def boards(self, market, kind, query, offset, limit):
        args = {"market": market, "kind": kind, "q": query, "offset": offset, "limit": limit}
        predicate = """b.active=1 AND b.kind='gn' AND (:market='' OR b.market=:market) AND (:kind='' OR b.kind=:kind)
            AND (:q='' OR instr(lower(b.name), lower(:q))>0 OR instr(lower(b.id), lower(:q))>0)"""
        total = self.db.execute("SELECT COUNT(*) FROM catalog_boards b WHERE " + predicate, args).fetchone()[0]
        rows = self.db.execute(f"""
            SELECT id,name,market,kind,expected,updated,
                (SELECT COUNT(*) FROM catalog_members m WHERE m.board=b.id) AS count
            FROM catalog_boards b WHERE {predicate}
            ORDER BY b.name,b.id LIMIT :limit OFFSET :offset
        """, args)
        return {"total": total, "rows": [dict(row) for row in rows]}

    def securities(self, market, board, query, offset, limit, tag="", concept=""):
        try:
            exact = catalog_symbol(query) if query else ""
        except ValueError:
            exact = ""
        args = {"market": market, "board": board, "q": query, "exact": exact, "tag": tag, "concept": concept, "limit": limit, "offset": offset}
        predicate = """(:market='' OR s.market=:market)
            AND (:board='' OR EXISTS(SELECT 1 FROM catalog_members m JOIN catalog_boards b ON m.board=b.id
                WHERE m.symbol=s.symbol AND m.board=:board AND b.active=1 AND b.kind='gn'))
            AND (:concept='' OR s.symbol IN (SELECT m.symbol FROM catalog_boards b JOIN catalog_members m ON m.board=b.id
                WHERE (:market='' OR b.market=:market) AND b.kind='gn' AND b.active=1 AND instr(lower(b.name),lower(:concept))>0))
            AND (:tag='' OR s.currency=:tag OR s.exchange=:tag OR s.instrument=:tag)
            AND (:q='' OR s.symbol=:exact OR instr(lower(s.symbol),lower(:q))>0 OR instr(lower(s.name),lower(:q))>0
                OR instr(lower(s.source_code),lower(:q))>0)"""
        total = self.db.execute("SELECT COUNT(*) FROM catalog_securities s WHERE " + predicate, args).fetchone()[0]
        rows = [dict(row) for row in self.db.execute(f"""
            SELECT * FROM catalog_securities s WHERE {predicate}
            ORDER BY CASE WHEN s.symbol=:exact THEN 0 ELSE 1 END,s.market,s.symbol LIMIT :limit OFFSET :offset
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
            for attempt in range(3):
                try:
                    return await loader(self.client, *args)
                except (httpx.HTTPError, ValueError):
                    if attempt == 2:
                        raise
                    await asyncio.sleep(0.5 * (attempt + 1))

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
    if origin and not ORIGIN.fullmatch(origin):
        raise HTTPException(403, "仅接受本地工作台的证券目录请求")


@router.get("/status")
async def universe_status(request: Request):
    return request.app.state.catalog_sync.status()


@router.get("/boards")
async def universe_boards(request: Request, market: str = "", kind: str = "", q: str = Query("", max_length=80),
                          offset: int = Query(0, ge=0, le=MAX_ROWS), limit: int = Query(30, ge=1, le=60)):
    return request.app.state.catalog_sync.store.boards(market, kind, q.strip(), offset, limit)


@router.get("/securities")
async def universe_securities(request: Request, market: str = "", board: str = Query("", max_length=80),
                              concept: str = Query("", max_length=80), tag: str = Query("", max_length=48), q: str = Query("", max_length=80),
                              offset: int = Query(0, ge=0, le=MAX_ROWS), limit: int = Query(30, ge=1, le=60)):
    return request.app.state.catalog_sync.store.securities(market, board, q.strip(), offset, limit, tag, concept.strip())


@router.get("/securities/{symbol}")
async def universe_security(request: Request, symbol: str):
    try:
        row = request.app.state.catalog_sync.store.get_security(catalog_symbol(symbol))
    except ValueError:
        row = None
    if not row:
        raise HTTPException(404, "证券尚未收录")
    return row


@router.post("/sync", status_code=202)
async def universe_sync(request: Request):
    local_mutation(request)
    await body_for(request, "同步请求")
    sync = request.app.state.catalog_sync
    recent = sync.attempted and datetime.now(timezone.utc) - datetime.fromisoformat(sync.attempted) < timedelta(minutes=2)
    if not sync.running and not recent:
        sync.event.set()
    return sync.status()


@router.post("/lookup")
async def universe_lookup(request: Request):
    local_mutation(request)
    payload = await body_for(request, "证券查询")
    try:
        symbol = catalog_symbol(payload.get("symbol"))
    except ValueError as exc:
        raise HTTPException(422, "请输入有效证券代码，例如 0700.HK、7203.T、005930.KS 或 D05.SI") from exc
    if symbol in INDEX_SYMBOLS:
        raise HTTPException(422, "该代码是指数")
    return await request.app.state.catalog_sync.lookup(symbol)
