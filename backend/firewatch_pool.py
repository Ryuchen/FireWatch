"""Limit-up and limit-down pools: the candidate list a screening step needs during a session.

East Money's pool feed counts the board (`tc`) even when it hands back no rows, so an empty pool is
a feed condition, not an error.  Field names are read from several spellings because the endpoint
has changed them before.
"""

from datetime import datetime

from firewatch_data import call, number
from firewatch_sources import CN, normalize

POOL_URLS = {"zt": "https://push2ex.eastmoney.com/getTopicZTPool", "dt": "https://push2ex.eastmoney.com/getTopicDTPool"}
POOL_UT = "7eea3edcaed734bea9cbfc24409ed989"
POOL_DPT = "wz.ztzt"
POOL_REFERER = "https://quote.eastmoney.com/"
POOL_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"
POOL_KINDS = ("zt", "dt")


def pool_symbol(item):
    """East Money gives a bare code plus a market flag; exchange prefixes decide the canonical symbol."""
    code = str(item.get("code") or "")
    if not code.isdigit():
        return None
    market = item.get("market")
    if code.startswith(("6", "9")):
        return "sh" + code
    if code.startswith(("0", "3")):
        return "sz" + code if market in (0, 1, None) else "bj" + code
    if code.startswith("4") or code.startswith("8"):
        return "bj" + code
    return None


def parse_pool(payload, cutoff):
    """One row per stock on the board, strongest move first, with streak and turnover money."""
    data = payload.get("data") or {}
    rows = []
    for item in data.get("pool") or []:
        symbol = pool_symbol(item)
        if symbol is None:
            continue
        price = number(item.get("p")) or number(item.get("price"))
        percent = number(item.get("zdp")) or number(item.get("percent")) or number(item.get("pct"))
        if price is None or percent is None:
            continue
        rows.append({
            "symbol": symbol,
            "name": str(item.get("name") or ""),
            "price": price,
            "percent": percent,
            "streak": int(number(item.get("lbc")) or 1),
            "turnover_amount": number(item.get("fund")) or number(item.get("amount")),
            "first_limit_time": str(item.get("t1") or item.get("first_time") or ""),
            "final_limit_time": str(item.get("t2") or item.get("last_time") or ""),
            "industry": str(item.get("hyr") or item.get("industry") or ""),
            "provider": "eastmoney",
        })
    rows.sort(key=lambda row: (-row["streak"], -row["percent"]))
    stamp = str(data.get("qdate") or "")
    return {"date": f"{stamp[:4]}-{stamp[4:6]}-{stamp[6:8]}" if len(stamp) == 8 else None,
            "count": int(number(data.get("tc")) or len(rows)), "rows": rows}


async def eastmoney_pool(client, kind, cutoff):
    if kind not in POOL_KINDS:
        return {"date": None, "count": 0, "rows": []}
    response = await call(client, "eastmoney", POOL_URLS[kind],
                          {"ut": POOL_UT, "dpt": POOL_DPT, "Pageindex": 0, "pagesize": 40,
                           "sort": "percent:desc" if kind == "zt" else "fund:asc", "first": 1, "last": 1},
                          headers={"Referer": POOL_REFERER, "User-Agent": POOL_UA, "Accept": "application/json"})
    return parse_pool(response.json(), cutoff)
