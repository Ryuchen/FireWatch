"""Hong Kong disclosure feed: HKEXnews title search.

The listing site answers without cookies, but it needs a browser User-Agent plus a Referer pointing
at the search page itself. One company's filings come back as a GET of the search page with
`lang`, `market` and the listing table's `i` id — sending `from`/`to` instead returns zero rows, and
sending the table's `s` id also returns zero rows. The endpoint cannot filter by date range and caps
every request at 100 rows, so an announcement list is a recent window, not a searchable archive.
"""
import re
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

from firewatch_data import call
from firewatch_sources import market_for, normalize

HKEX = "https://www1.hkexnews.hk"
TITLE_SEARCH = HKEX + "/search/titlesearch.xhtml"
STOCK_MAP = HKEX + "/ncms/script/eds/activestock_sehk_e.json"
GEM_MAP = HKEX + "/ncms/script/eds/activestock_gem_e.json"
HKEX_UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
           "(KHTML, like Gecko) Chrome/120.0 Safari/537.36")
HKEX_HEADERS = {"User-Agent": HKEX_UA, "Referer": TITLE_SEARCH + "?lang=zh"}
HK_ZONE = ZoneInfo("Asia/Hong_Kong")
PAGE_LIMIT = 100

# The stock code table is a static JSON the site refreshes on listing changes; one fetch a day is
# enough, and a stale entry only costs one missing company.
MAP_TTL = 24 * 3600
_map_cache = {"at": 0.0, "ids": {}}


def hkex_ticker(symbol):
    """`0700.HK` -> `0700`, `HSI.HK` -> None (indices publish no announcements)."""
    if market_for(symbol) != "HK":
        return None
    head = symbol.split(".")[0]
    try:
        return str(int(head)).zfill(5)
    except ValueError:
        return None


def stock_ids(payload):
    """`{"i":5,"c":"00005","n":"HSBC HOLDINGS","s":6994}` -> `{"00005": 5}`.

    `i` is the id the title search takes; `s` is an internal id that answers zero rows there.
    """
    if isinstance(payload, list):
        return {str(item.get("c")).zfill(5): item.get("i") for item in payload if isinstance(item, dict) and item.get("i")}
    return {}


async def hkex_stock_id(client, ticker):
    ids = _map_cache["ids"]
    if not ids or (datetime.now(timezone.utc).timestamp() - _map_cache["at"]) > MAP_TTL:
        payload = (await call(client, "hkex", STOCK_MAP, headers=HKEX_HEADERS)).json()
        ids = stock_ids(payload)
        _map_cache.update(at=datetime.now(timezone.utc).timestamp(), ids=ids)
    return ids.get(ticker)


ROW = re.compile(r"<tr\b[^>]*>(.*?)</tr>", re.S)
# Every cell wraps its label in a mobile-heading span, so the value patterns skip the label instead
# of anchoring on it; the release time is the only timestamp in a row.
RELEASE = re.compile(r"(\d{2}/\d{2}/\d{4} \d{2}:\d{2})")
CODE = re.compile(r"stock-short-code\">(?:<span[^>]*>[^<]*</span>)?\s*(\d{4,5})")
NAME = re.compile(r"stock-short-name\">(?:<span[^>]*>[^<]*</span>)?\s*([^<\n]+)")
HEADLINE = re.compile(r'class="headline">(.*?)</div>', re.S)
LINK = re.compile(r'<a href="(/listedco/listconews/[^"]+)"[^>]*>(.*?)</a>', re.S)


def clean(value):
    """Drop the markup the site wraps titles in and collapse the whitespace it leaves behind."""
    return " ".join(re.sub(r"<[^>]+>", " ", value or "").split())


def announcement_date(value, cutoff):
    try:
        at = datetime.strptime(value, "%d/%m/%Y %H:%M").replace(tzinfo=HK_ZONE)
    except ValueError:
        return None
    return at if at.date() <= cutoff.date() else None


def parse_announcements(text, cutoff):
    """Rows newest first, each with the PDF link the site hands back."""
    items = []
    seen = set()
    for match in ROW.finditer(text or ""):
        row = match.group(1)
        stamp = announcement_date(RELEASE.search(row).group(1) if RELEASE.search(row) else "", cutoff)
        link = LINK.search(row)
        if stamp is None or link is None:
            continue
        url = HKEX + link.group(1)
        if url in seen:
            continue
        seen.add(url)
        code = CODE.search(row)
        name = NAME.search(row)
        marked = HEADLINE.search(row)
        headline = clean(marked.group(1)) if marked else ""
        items.append({"symbol": normalize(code.group(1) + ".HK") if code else None,
                      "name": clean(name.group(1)) if name else "",
                      "category": headline,
                      "title": clean(link.group(2)) or headline,
                      "date": stamp.isoformat(),
                      "url": url,
                      "provider": "hkex"})
    return items


async def hkex_announcements(client, symbol, cutoff, limit=PAGE_LIMIT):
    """Recent disclosures for one listed company; empty when the code is not in the listing table."""
    ticker = hkex_ticker(symbol)
    if ticker is None:
        return []
    stock_id = await hkex_stock_id(client, ticker)
    if not stock_id:
        return []
    response = await call(client, "hkex", TITLE_SEARCH,
                          params={"lang": "zh", "market": "SEHK", "stockId": stock_id, "category": 0},
                          headers=HKEX_HEADERS, timeout=10)
    return parse_announcements(response.text, cutoff)[:limit]
