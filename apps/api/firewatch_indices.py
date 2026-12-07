"""Index constituent lists.

Three sources answer, each with its own honesty limits: Sina publishes the CSI 300 board in full
(GBK, paginated), CSI publishes the top-10 weights of the indices it owns, Nasdaq publishes the
NASDAQ-100 list, and HKEX publishes a CSV only for the indices it owns itself. The Hang Seng family
(HSI / HSCEI / HSTECH) has no free machine-readable list — the site behind it needs SSO — so those
indices are reported as unsupported rather than filled with a look-alike list.
"""
import csv
import re
from datetime import datetime, timedelta

from firewatch_data import call, json_loads, number
from firewatch_sources import normalize

SINA_NODE = {"sh000300": "hs300"}   # verified: only `hs300` answers; other nodes return an empty board
SINA_BOARD = "https://vip.stock.finance.sina.com.cn/quotes_service/api/json_v2.php/Market_Center.getHQNodeData"
SINA_COUNT = "https://vip.stock.finance.sina.com.cn/quotes_service/api/json_v2.php/Market_Center.getHQNodeStockCount"
SINA_PAGE = 80
CSINDEX = "https://www.csindex.com.cn/csindex-home"
CSINDEX_REFERER = "https://www.csindex.com.cn/"
NASDAQ_LIST = "https://api.nasdaq.com/api/quote/list-type/nasdaq100"
# Akamai hangs the request when the research client sends no User-Agent at all; a plain one is enough.
NASDAQ_HEADERS = {"User-Agent": "Mozilla/5.0 FireWatch/1.0"}
HKEX_CSV = "https://www.hkex.com.hk/-/media/HKEX_Common/Market/Indices/Constituent-List/{code}-cons_{stamp}.csv"
HKEX_REFERER = "https://www.hkex.com.hk/"
# HKEX's own indices. `HKEXT100` is the HKEX Tech 100, which is not the Hang Seng Tech Index.
HKEX_INDEXES = {"HKEXT100": "HKEXT100", "HKEXAI": "HKEXAI", "HKEXSEMI": "HKEXSEMI",
                "HKEXUST": "HKEXUST", "HKEXBML": "HKEXBML", "HKEXKRXS": "HKEXKRXS"}
HKEX_LOOKBACK = 10
CSI_CODE = re.compile(r"^(?:sh|sz)(0\d{5})$")


def constituent_source(index):
    """Which provider can list this index, plus what it actually gives us."""
    if index in HKEX_INDEXES:
        return ("hkex", HKEX_INDEXES[index], "full")
    if index == "NASDAQ100":
        return ("nasdaq", None, "full")
    if index in SINA_NODE:
        return ("sina", SINA_NODE[index], "full")
    match = CSI_CODE.match(index)
    if match:
        return ("csindex", match.group(1), "top10")
    return (None, None, None)


def parse_sina_constituents(payload, cutoff):
    """Sina's board rows carry quotes but no weights, so the weight column stays None."""
    rows = []
    for item in payload if isinstance(payload, list) else []:
        symbol = normalize(str(item.get("symbol") or ""))
        if not symbol:
            continue
        rows.append({"symbol": symbol, "name": str(item.get("name") or ""), "weight": None})
    return rows


def parse_csindex_top10(payload, cutoff):
    """Only the ten largest weights, dated. Missing data answers `weightList: null`, not an error."""
    data = payload.get("data") if isinstance(payload, dict) else None
    if not data or not data.get("weightList"):
        return []
    rows = []
    for item in data["weightList"]:
        symbol = normalize(str(item.get("securityCode") or ""))
        if symbol:
            rows.append({"symbol": symbol, "name": str(item.get("securityName") or ""),
                         "weight": number(item.get("weight"))})
    return rows


def parse_nasdaq(payload, cutoff):
    """Nasdaq's list page: symbol, company name and market cap as display strings."""
    data = ((payload or {}).get("data") or {}).get("data") or {}
    rows = []
    for item in data.get("rows") or []:
        symbol = normalize(str(item.get("symbol") or ""))
        if symbol:
            rows.append({"symbol": symbol, "name": str(item.get("companyName") or "").strip(),
                         "weight": None, "market_cap": number(re.sub(r"[,$]", "", str(item.get("marketCap") or "")))})
    return rows


def parse_hkex_csv(text, cutoff):
    """Header line names the index, the next line dates it, then `RIC,Name,Weighting` rows."""
    lines = (text or "").splitlines()
    as_of = None
    rows = []
    for line in lines:
        stamp = re.search(r"Data as of (\d{2} \w{3} \d{4})", line)
        if stamp:
            try:
                as_of = datetime.strptime(stamp.group(1), "%d %b %Y").date().isoformat()
            except ValueError:
                pass
            continue
        parts = [part.strip() for part in next(csv.reader([line]))]
        if len(parts) >= 3 and re.fullmatch(r"\d{4}\.HK", parts[0]):
            rows.append({"symbol": normalize(parts[0]), "name": parts[1], "weight": number(parts[2].rstrip("%"))})
    return rows, as_of


async def hkex_constituents(client, code, cutoff):
    """The CSV is published per business day, so walk backwards until one answers."""
    for offset in range(HKEX_LOOKBACK):
        stamp = (cutoff.date() - timedelta(days=offset)).strftime("%Y%m%d")
        try:
            response = await call(client, "hkex", HKEX_CSV.format(code=code, stamp=stamp),
                                  headers={"Referer": HKEX_REFERER}, timeout=10)
        except Exception:
            continue
        rows, as_of = parse_hkex_csv(response.text, cutoff)
        if rows:
            return {"source": "hkex", "coverage": "full", "as_of": as_of, "rows": rows}
    return {"source": "hkex", "coverage": "full", "as_of": None, "rows": []}


async def constituents(client, index, cutoff):
    """Constituent list for one index, or None when no free machine-readable source exists."""
    provider, key, coverage = constituent_source(index)
    if provider is None:
        return None
    if provider == "sina":
        count = (await call(client, "sina", SINA_COUNT, params={"node": key}, timeout=10)).text.strip()
        total = int(count) if re.fullmatch(r"\d+", count) else 0
        rows = []
        for page in range(1, max(1, -(-total // SINA_PAGE)) + 1):
            response = await call(client, "sina", SINA_BOARD,
                                  params={"page": page, "num": SINA_PAGE, "sort": "symbol", "asc": 1, "node": key},
                                  timeout=10)
            rows.extend(parse_sina_constituents(json_loads(response.content.decode("gb18030", errors="replace")), cutoff))
            if len(rows) >= total:
                break
        return {"source": "sina", "coverage": "full", "as_of": None, "rows": rows,
                "declared_count": total, "note": "新浪榜单不含权重；成分按半年调整。"}
    if provider == "csindex":
        payload = (await call(client, "csindex", f"{CSINDEX}/index/weight/top10new/{key}",
                              headers={"Referer": CSINDEX_REFERER}, timeout=10)).json()
        rows = parse_csindex_top10(payload, cutoff)
        if not rows:
            return None
        return {"source": "csindex", "coverage": "top10", "as_of": (payload.get("data") or {}).get("updateDate"),
                "rows": rows, "note": "中证指数只公开前十大权重；全量成分需要授权。"}
    if provider == "nasdaq":
        payload = (await call(client, "nasdaq", NASDAQ_LIST, headers=NASDAQ_HEADERS, timeout=20)).json()
        rows = parse_nasdaq(payload, cutoff)
        stamp = ((payload or {}).get("data") or {}).get("date")
        try:
            as_of = datetime.strptime(stamp, "%b %d, %Y").date().isoformat()
        except (TypeError, ValueError):
            as_of = None
        return {"source": "nasdaq", "coverage": "full", "as_of": as_of, "rows": rows,
                "note": "纳斯达克 100 榜单；权重不在这个接口里。"}
    return await hkex_constituents(client, key, cutoff)
