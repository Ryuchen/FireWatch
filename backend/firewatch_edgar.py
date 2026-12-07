"""US disclosures straight from EDGAR.

SEC serves these endpoints only to a declared automated tool: a single `User-Agent` carrying a
contact address.  Adding `Accept`, `Accept-Language` or browser headers gets a 403 block page, so
this module sends nothing else.
"""

import re
from datetime import datetime

from firewatch_data import call
from firewatch_sources import market_for, normalize

SEC_UA = "FireWatch research firewatch@example.com"
EDGAR = "https://www.sec.gov"
TICKER_MAP = EDGAR + "/files/company_tickers.json"
BROWSE = EDGAR + "/cgi-bin/browse-edgar"
EFTS = "https://efts.sec.gov/LATEST/search-index"
PAGE_COUNTS = (10, 20, 30, 40, 50, 60, 70, 80, 90, 100)


def ticker_of(symbol):
    """Our canonical US symbols are plain tickers; anything with an exchange suffix is trimmed."""
    key = normalize(symbol)
    ticker = key.split(".")[0] if "." in key else key
    return ticker.upper() if market_for(key) == "US" else None


def page_count(count):
    """EDGAR only accepts fixed page sizes; take the closest allowed value at least as large."""
    return next(value for value in PAGE_COUNTS if value >= count) if count <= max(PAGE_COUNTS) else max(PAGE_COUNTS)


def parse_cik(payload, ticker):
    for entry in (payload or {}).values():
        if str(entry.get("ticker") or "").upper() == ticker:
            return f"{int(entry.get('cik_str') or 0):010d}"
    return None


def filing_url(cik, accession):
    return f"{EDGAR}/Archives/edgar/data/{int(cik)}/{accession.replace('-', '')}/{accession}-index.htm"


def parse_filings(text, cik, cutoff):
    """Rows of the EDGAR company list: form, accession, filing date, and the document index page."""
    rows = []
    for row in re.findall(r"<tr>(.*?)</tr>", text or "", re.S):
        accession = re.search(r"Acc-no:\s*(\d{10}-\d{2}-\d{6})", row)
        stamp = re.search(r"<td>(\d{4}-\d{2}-\d{2})</td>", row)
        form = re.search(r"<td nowrap=\"nowrap\">([A-Za-z0-9\-]+)</td>", row)
        if not accession or not stamp:
            continue
        try:
            filed = datetime.strptime(stamp.group(1), "%Y-%m-%d")
        except ValueError:
            continue
        if filed.date() > cutoff.date():
            continue
        description = re.sub(r"&nbsp;|&#160;", " ", re.sub(r"<[^>]+>", " ", row))
        description = re.sub(r"\s+", " ", description).strip()
        rows.append({"form": form.group(1) if form else None, "accession": accession.group(1),
                     "filed": stamp.group(1), "url": filing_url(cik, accession.group(1)),
                     "title": description[:160], "provider": "edgar"})
    rows.sort(key=lambda row: row["filed"], reverse=True)
    return rows


def parse_search(payload, cutoff, cik=None):
    """EDGAR full-text search hits: `accession:filename` plus the form and filing date."""
    rows = []
    for hit in ((payload or {}).get("hits") or {}).get("hits") or []:
        identifier = str(hit.get("_id") or "")
        accession, _, filename = identifier.partition(":")
        source = hit.get("_source") or {}
        filed = str(source.get("file_date") or "")
        try:
            stamp = datetime.strptime(filed[:10], "%Y-%m-%d")
        except ValueError:
            continue
        if stamp.date() > cutoff.date():
            continue
        ciks = [str(value) for value in (source.get("ciks") or [])]
        if cik is not None and cik not in ciks:
            continue   # EDGAR ignores `cics` without a query term, so keep only the issuer's hits
        hit_cik = ciks[0] if ciks else None
        rows.append({"form": source.get("form") or (source.get("root_forms") or [None])[0],
                     "accession": accession, "filed": filed[:10], "filename": filename or "",
                     "url": filing_url(hit_cik, accession) if hit_cik else None,
                     "title": (source.get("display_names") or [filename or ""])[0][:160], "provider": "edgar"})
    rows.sort(key=lambda row: row["filed"], reverse=True)
    return rows


async def edgar_cik(client, symbol):
    ticker = ticker_of(symbol)
    if not ticker:
        return None
    response = await call(client, "edgar", TICKER_MAP, headers={"User-Agent": SEC_UA})
    return parse_cik(response.json(), ticker)


async def edgar_filings(client, symbol, cutoff, form=None, count=20):
    """The company's filing list.  `type=all` answers with an empty page, so an empty
    `type` is what means every filing type."""
    cik = await edgar_cik(client, symbol)
    if not cik:
        return []
    response = await call(client, "edgar", BROWSE,
                          {"action": "getcompany", "CIK": cik, "type": form or "",
                           "owner": "include", "count": page_count(count)},
                          headers={"User-Agent": SEC_UA})
    return parse_filings(response.text, cik, cutoff)


async def edgar_search(client, symbol, query, cutoff, form=None, size=20):
    """Full-text search inside filings.  EDGAR needs a query term; a cik alone is ignored."""
    cik = await edgar_cik(client, symbol)
    if not cik:
        return []
    response = await call(client, "edgar", EFTS,
                          {"q": f'"{query}"' if query else '"annual report"', "cics": cik,
                           **({"forms": form} if form else {}), "size": size},
                          headers={"User-Agent": SEC_UA})
    return parse_search(response.json(), cutoff, cik)
