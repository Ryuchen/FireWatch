"""Numeric fundamentals for mainland listings: quarterly figures as numbers, not PDF links.

The East Money data centre answers with one row per report period.  Prices never come from here;
these are the values a screening condition needs, so they carry a report date and an update date.
"""

import asyncio
import re
from datetime import datetime
from html import unescape

import httpx

from firewatch_company import security_code
from firewatch_data import FINANCIAL_CHANNELS, call, chain_for, number
from firewatch_sources import INDEX_SYMBOLS, cnkey, normalize

DATACENTER = "https://datacenter.eastmoney.com/securities/api/data/v1/get"
MAIN_REPORT = "RPT_F10_FINANCE_MAINFINADATA"
DATA_REFERER = "https://emweb.eastmoney.com/"
DATA_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"
FIELDS = ("REPORT_DATE,REPORT_TYPE,TOTALOPERATEREVE,TOTALOPERATEREVETZ,PARENTNETPROFIT,PARENTNETPROFITTZ,"
          "KCFJCXSYJLR,XSMLL,XSJLL,ROEJQ,ROIC,EPSJB,BPS,ZCFZL,JYXJLYYSR,STAFF_NUM,CURRENCY,UPDATE_DATE")
PAGE_SIZE = 12

SINA_GUIDE = ("https://money.finance.sina.com.cn/corp/go.php/"
              "vFD_FinancialGuideLine/stockid/{code}/ctrl/{year}/displaytype/4.phtml")
SINA_UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
           "(KHTML, like Gecko) Chrome/138.0.0.0 Safari/537.36")
SINA_REFERER = "https://finance.sina.com.cn/"
SINA_GUIDE_YEARS = 4
SINA_TABLE = re.compile(r"<table[^>]*>.*?</table>", re.S)
SINA_ROW = re.compile(r"<tr[^>]*>(.*?)</tr>", re.S)
SINA_CELL = re.compile(r"<t[dh][^>]*>(.*?)</t[dh]>", re.S)
SINA_TAGS = re.compile(r"<[^>]+>")
# Guide-line labels → series schema.  The page carries ratios, not absolutes: revenue and
# net_profit stay None.  roic has no guide-line equivalent (总资产报酬率 is return on assets,
# not return on invested capital), so it stays None rather than borrowing a neighbour.
SINA_LABELS = {
    "净资产收益率(%)": "roe",
    "销售净利率(%)": "net_margin",
    "销售毛利率(%)": "gross_margin",
    "加权每股收益(元)": "eps",
    "每股净资产_调整后(元)": "book_value_per_share",
    "资产负债率(%)": "debt_ratio",
    "主营业务收入增长率(%)": "revenue_yoy",
    "净利润增长率(%)": "net_profit_yoy",
    "经营现金净流量对销售收入比率(%)": "cash_to_revenue",
    "扣除非经常性损益后的净利润(元)": "deducted_profit",
}


def report_period(value, cutoff):
    """`2026-09-30 00:00:00` becomes `2026Q3`; anything in the future is not a finished report."""
    stamp = str(value or "")[:10]
    try:
        at = datetime.strptime(stamp, "%Y-%m-%d")
    except ValueError:
        return None
    if at.date() > cutoff.date():
        return None
    return f"{at.year}Q{(at.month - 1) // 3 + 1}"


def parse_series(payload, cutoff, *, require_publication=False):
    """One row per finished report period, newest first.  Percentages stay percent, amounts stay yuan."""
    rows = ((payload.get("result") or {}).get("data") or [])
    out = []
    for row in rows:
        period = report_period(row.get("REPORT_DATE"), cutoff)
        if period is None:
            continue
        report_date = str(row["REPORT_DATE"])[:10]
        updated = str(row.get("UPDATE_DATE") or "")[:10]
        if updated and (report_period(updated, cutoff) is None or updated < report_date):
            continue
        if not updated and require_publication:
            continue
        revenue = number(row.get("TOTALOPERATEREVE"))
        profit = number(row.get("PARENTNETPROFIT"))
        if revenue is None and profit is None:
            continue
        out.append({
            "period": period,
            "report_date": report_date,
            "as_of": updated or None,
            "revenue": revenue,
            "revenue_yoy": number(row.get("TOTALOPERATEREVETZ")),
            "net_profit": profit,
            "net_profit_yoy": number(row.get("PARENTNETPROFITTZ")),
            "deducted_profit": number(row.get("KCFJCXSYJLR")),
            "gross_margin": number(row.get("XSMLL")),
            "net_margin": number(row.get("XSJLL")),
            "roe": number(row.get("ROEJQ")),
            "roic": number(row.get("ROIC")),
            "eps": number(row.get("EPSJB")),
            "book_value_per_share": number(row.get("BPS")),
            "debt_ratio": number(row.get("ZCFZL")),
            "cash_to_revenue": number(row.get("JYXJLYYSR")),
            "staff": number(row.get("STAFF_NUM")),
            "currency": row.get("CURRENCY") or "CNY",
            "provider": "eastmoney",
        })
    out.sort(key=lambda row: row["report_date"], reverse=True)
    return out


async def eastmoney_series(client, symbol, cutoff, pages=3, *, require_publication=False):
    """CN listings only; the data centre filter syntax needs the `SECUCODE`-style code."""
    if not cnkey(symbol):
        return []
    code = security_code(symbol)
    rows = []
    for page in range(1, pages + 1):
        response = await call(client, "eastmoney", DATACENTER, {
            "reportName": MAIN_REPORT, "columns": FIELDS, "filter": f'(SECURITY_CODE="{code[:6]}")',
            "pageSize": PAGE_SIZE, "pageNumber": page, "sortColumns": "REPORT_DATE", "sortTypes": -1,
            "source": "SECURITY", "client": "PC",
        }, headers={"Referer": DATA_REFERER, "User-Agent": DATA_UA, "Accept": "application/json"})
        payload = response.json()
        rows.extend(parse_series(payload, cutoff, require_publication=require_publication))
        if len((payload.get("result") or {}).get("data") or []) < PAGE_SIZE:
            break
    seen = set()
    unique = []
    for row in rows:
        if row["period"] not in seen:
            seen.add(row["period"])
            unique.append(row)
    return unique


def _sina_cell_text(cell):
    return unescape(SINA_TAGS.sub("", cell)).replace("\xa0", " ").strip()


def parse_guide_line(text, cutoff):
    """Sina's transposed guide-line table → the same row shape parse_series emits.

    Row 0 is the security title, the 报告日期 row carries one column per finished quarter
    (newest first), and the body alternates single-cell category headers with indicator
    rows.  "--" means the site publishes nothing for that cell; a report date where every
    mapped value is missing is dropped rather than emitted empty.
    """
    table = next((block for block in SINA_TABLE.findall(text)
                  if "报告日期" in block and "净资产收益率" in block), None)
    if table is None:
        return []
    rows = [[_sina_cell_text(cell) for cell in SINA_CELL.findall(row)]
            for row in SINA_ROW.findall(table)]
    header = next((row for row in rows if row and row[0] == "报告日期"), None)
    if header is None:
        return []
    dates = header[1:]
    columns = {}
    for row in rows:
        if len(row) >= 2 and row[0] in SINA_LABELS:
            columns[SINA_LABELS[row[0]]] = [number(cell) for cell in row[1:1 + len(dates)]]
    out = []
    for index, day in enumerate(dates):
        period = report_period(day, cutoff)
        if period is None:
            continue
        mapped = {field: values[index] for field, values in columns.items() if index < len(values)}
        if not any(value is not None for value in mapped.values()):
            continue
        out.append({"period": period, "report_date": day, "as_of": None,
                    "revenue": None, "revenue_yoy": mapped.get("revenue_yoy"),
                    "net_profit": None, "net_profit_yoy": mapped.get("net_profit_yoy"),
                    "deducted_profit": mapped.get("deducted_profit"),
                    "gross_margin": mapped.get("gross_margin"),
                    "net_margin": mapped.get("net_margin"),
                    "roe": mapped.get("roe"), "roic": None, "eps": mapped.get("eps"),
                    "book_value_per_share": mapped.get("book_value_per_share"),
                    "debt_ratio": mapped.get("debt_ratio"),
                    "cash_to_revenue": mapped.get("cash_to_revenue"),
                    "staff": None, "currency": "CNY", "provider": "sina"})
    out.sort(key=lambda row: row["report_date"], reverse=True)
    return out


async def sina_series(client, symbol, cutoff, years=SINA_GUIDE_YEARS):
    """Sina's financial guide line as the second source for mainland ratios.

    The page is gb18030 HTML keyed by the bare six-digit code, so sh/sz only — BJ codes
    are not in the guide line and HK/US never reach here.  A year page that answers with
    an error fails the whole fallback: financial_series treats a raised fallback behind an
    empty primary as "no data", and both feeds erroring as a broken chain.
    """
    code = normalize(symbol)
    if not cnkey(code) or not (code.startswith("sh") or code.startswith("sz")):
        return []
    rows = []
    for year in range(cutoff.year, cutoff.year - years, -1):
        response = await call(client, "sina", SINA_GUIDE.format(code=code[2:], year=year),
                              headers={"User-Agent": SINA_UA, "Referer": SINA_REFERER})
        rows.extend(parse_guide_line(response.content.decode("gb18030"), cutoff))
    seen, unique = set(), []
    for row in rows:
        if row["period"] not in seen:
            seen.add(row["period"])
            unique.append(row)
    return unique


async def financial_series(client, symbol, cutoff):
    """Provider chain for fundamentals: the data centre first, sina's guide line as fallback.

    One feed answering with an empty series is a data condition; the chain only fails when
    both feeds error, so the route keeps answering 502 for a genuinely broken pair.
    """
    key = normalize(symbol)
    if key in INDEX_SYMBOLS or not cnkey(key):
        return []
    rows, failures = [], []
    adapters = {"eastmoney": eastmoney_series, "sina": sina_series, **FINANCIAL_CHANNELS}
    chain = chain_for("fundamentals", "CN")
    for provider in chain:
        fetch = adapters[provider]
        try:
            async with asyncio.timeout(4):
                rows = await fetch(client, key, cutoff)
        except (TimeoutError, httpx.HTTPError, ValueError, KeyError, TypeError, IndexError, AttributeError) as exc:
            failures.append(exc)
            continue
        if rows:
            return rows
    if len(failures) == len(chain):
        raise failures[-1]
    return []
