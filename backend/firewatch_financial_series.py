"""Numeric fundamentals for mainland listings: quarterly figures as numbers, not PDF links.

The East Money data centre answers with one row per report period.  Prices never come from here;
these are the values a screening condition needs, so they carry a report date and an update date.
"""

from datetime import datetime

from firewatch_company import security_code
from firewatch_data import call, number
from firewatch_sources import INDEX_SYMBOLS, cnkey, normalize

DATACENTER = "https://datacenter.eastmoney.com/securities/api/data/v1/get"
MAIN_REPORT = "RPT_F10_FINANCE_MAINFINADATA"
DATA_REFERER = "https://emweb.eastmoney.com/"
DATA_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"
FIELDS = ("REPORT_DATE,REPORT_TYPE,TOTALOPERATEREVE,TOTALOPERATEREVETZ,PARENTNETPROFIT,PARENTNETPROFITTZ,"
          "KCFJCXSYJLR,XSMLL,XSJLL,ROEJQ,ROIC,EPSJB,BPS,ZCFZL,JYXJLYYSR,STAFF_NUM,CURRENCY,UPDATE_DATE")
PAGE_SIZE = 12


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


async def financial_series(client, symbol, cutoff):
    """Provider chain for fundamentals; today there is one verified feed and no fallback."""
    if symbol in INDEX_SYMBOLS:
        return []
    return await eastmoney_series(client, normalize(symbol), cutoff)
