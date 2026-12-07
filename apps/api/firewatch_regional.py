"""Public reference directories and daily market bars for Japan, Korea and Singapore."""

from datetime import datetime, time
from html.parser import HTMLParser
from io import BytesIO
import math
import re
from urllib.parse import quote
from zipfile import BadZipFile

from openpyxl import load_workbook
from openpyxl.utils.exceptions import InvalidFileException

from firewatch_sources import REGIONAL_INDEXES, UTC, exchange_timezone, market_currency, market_for, normalize, now

JPX_LIST = "https://www.jpx.co.jp/english/markets/statistics-equities/misc/tvdivq0000001vg2-att/data_e.xlsx"
KRX_LIST = "https://kind.krx.co.kr/corpgeneral/corpList.do?method=download"
SGX_LIST = "https://api.sgx.com/securities/v1.1"
YAHOO_CHART = "https://query1.finance.yahoo.com/v8/finance/chart/"
REGIONAL_FEEDS = {"jp-reference": ("JP", "JPX · 东证上市证券", JPX_LIST),
                  "kr-reference": ("KR", "韩国交易所 · KOSPI / KOSDAQ / KONEX", KRX_LIST),
                  "sg-reference": ("SG", "新加坡交易所 · 股票与信托", SGX_LIST)}
REGIONAL_MARKETS = frozenset({"JP", "KR", "SG"})


def record(code, name, market, exchange, instrument, groups=(), regions=(), industry=(), subindustry=(), currency=None):
    symbol = normalize(code)
    if not isinstance(name, str) or not name.strip() or market_for(symbol) != market:
        raise ValueError("Invalid regional security")
    row = (symbol, name.strip()[:120], market, currency or market_currency(symbol), exchange, instrument, code)
    profile = {"market": groups, "dy": regions, "hy": industry, "hy2": subindustry}
    return row, {key: tuple(dict.fromkeys(value.strip()[:120] for value in values
                                          if isinstance(value, str) and value.strip() not in {"", "-", "N/A"}))
                 for key, values in profile.items()}


def jpx_records(content):
    try:
        workbook = load_workbook(BytesIO(content), read_only=True, data_only=True)
        try:
            rows = workbook.worksheets[0].iter_rows(values_only=True)
            header = next(rows)
            if header[1:4] != ("Local Code", "Name (English)", "Section/Products"):
                raise ValueError("JPX worksheet header changed")
            products = {"ETFs/ ETNs": "ETF", "PRO Market": "GP", "REIT, Venture Funds, Country Funds and Infrastructure Funds": "REIT"}
            return [record(f"{code}.T", name, "JP", "TSE", products.get(group, "优先股" if len(str(code)) == 5 else "GP"),
                           (group,), (), (broad,), (industry,))
                    for _, code, name, group, _, industry, _, broad, *_ in rows
                    if code is not None and isinstance(group, str) and ("Market" in group or group in products)]
        finally:
            workbook.close()
    except (BadZipFile, InvalidFileException, KeyError, StopIteration, TypeError) as exc:
        raise ValueError("Malformed JPX directory") from exc


class KoreaTable(HTMLParser):
    def __init__(self):
        super().__init__()
        self.rows = []
        self.row = None
        self.cell = None

    def handle_starttag(self, tag, attrs):
        if tag == "tr":
            self.row = []
        elif tag in {"th", "td"} and self.row is not None:
            self.cell = []

    def handle_data(self, data):
        if self.cell is not None:
            self.cell.append(data)

    def handle_endtag(self, tag):
        if tag in {"th", "td"} and self.cell is not None:
            self.row.append(" ".join("".join(self.cell).split()))
            self.cell = None
        elif tag == "tr" and self.row is not None:
            self.rows.append(self.row)
            self.row = self.cell = None


def krx_records(content):
    table = KoreaTable()
    table.feed(content.decode("cp949"))
    if not table.rows or table.rows[0][:4] != ["회사명", "시장구분", "종목코드", "업종"]:
        raise ValueError("KRX table header changed")
    exchanges = {"유가": ("KS", "KOSPI"), "유가증권": ("KS", "KOSPI"), "코스닥": ("KQ", "KOSDAQ"), "코넥스": ("KN", "KONEX")}
    return [record(f"{code}.{exchanges[group][0]}", name, "KR", "KRX", "GP", (exchanges[group][1],), (region,), (industry,))
            for name, group, code, industry, _, _, _, _, _, region in table.rows[1:] if group in exchanges]


def sgx_records(data):
    instruments = {"stocks": "GP", "reits": "REIT", "businesstrusts": "信托", "adrs": "DR",
                   "retailpreferenceshares": "优先股", "etfs": "ETF"}
    rows = []
    for item in data.get("data", {}).get("prices", []):
        kind, code, currency = item.get("type"), item.get("nc"), item.get("cur")
        if kind not in instruments or not isinstance(code, str) or not code:
            continue
        group = {"MAINBOARD": "主板", "CATALIST": "凯利板"}.get(item.get("m"), item.get("m"))
        rows.append(record(f"{code}.SI", item.get("n"), "SG", "SGX", instruments[kind], (group,),
                           currency=currency if isinstance(currency, str) and re.fullmatch(r"[A-Z]{3}", currency) else None))
    return rows


async def regional_directory(client, feed):
    market, _, url = REGIONAL_FEEDS[feed]
    response = await client.get(url, headers={"User-Agent": "Mozilla/5.0"})
    response.raise_for_status()
    if len(response.content) > 5_000_000:
        raise ValueError("Oversized reference directory")
    rows = {"JP": jpx_records, "KR": krx_records}.get(market)
    result = rows(response.content) if rows else sgx_records(response.json())
    if not 100 <= len(result) <= 10000 or len({row[0] for row, _ in result}) != len(result):
        raise ValueError("Incomplete or duplicate regional directory")
    return result


def regional_source(symbol):
    return YAHOO_CHART + quote(REGIONAL_INDEXES.get(symbol, symbol), safe="")


def regional_result(payload, symbol):
    result = payload["chart"]["result"][0]
    if result["meta"]["symbol"] != REGIONAL_INDEXES.get(symbol, symbol):
        raise ValueError("Regional quote returned another security")
    return result


def closed_rows(result, symbol, cutoff, *, completed=True):
    zone = exchange_timezone(symbol)
    local = cutoff.astimezone(zone)
    close = time(17) if market_for(symbol) == "SG" else time(15, 30)
    fields = result["indicators"]["quote"][0]
    rows = []
    for index, stamp in enumerate(result.get("timestamp") or []):
        day = datetime.fromtimestamp(stamp, zone).date()
        if day > local.date() or (completed and day == local.date() and local.time() < close):
            continue
        values = {key: (fields.get(key) or [])[index] for key in ("open", "high", "low", "close", "volume")}
        if not all(isinstance(value, (float, int)) and math.isfinite(value) for value in values.values()):
            continue
        if (values["volume"] >= 0
                and 0 < values["low"] <= min(values["open"], values["close"]) <= max(values["open"], values["close"]) <= values["high"]):
            rows.append({"date": day.isoformat(), **values})
    return sorted(rows, key=lambda row: row["date"])


def regional_quote(payload, symbol):
    result = regional_result(payload, symbol)
    meta = result["meta"]
    current = meta["regularMarketPrice"]
    stamp = datetime.fromtimestamp(meta["regularMarketTime"], UTC)
    local_day = stamp.astimezone(exchange_timezone(symbol)).date().isoformat()
    rows = closed_rows(result, symbol, now(), completed=False)
    prior = next((row["close"] for row in reversed(rows) if row["date"] < local_day), None)
    # chartPreviousClose refers to the start of the chart, not necessarily yesterday.
    stamps = result.get("timestamp") or []
    if prior is None and len(stamps) == 1 and rows and rows[0]["date"] == local_day:
        prior = meta.get("chartPreviousClose")
    if not all(isinstance(value, (int, float)) and math.isfinite(value) and value > 0 for value in (prior, current)):
        raise ValueError("Missing comparable regional quote")
    current = round(current, 4)
    currency = market_currency(symbol) if symbol in REGIONAL_INDEXES else meta.get("currency")
    if not isinstance(currency, str) or not re.fullmatch(r"[A-Z]{3}", currency):
        raise ValueError("Invalid regional quote currency")
    last = rows[-1] if rows and rows[-1]["date"] == local_day else {}
    return dict(symbol=symbol, name=meta.get("shortName") or meta.get("longName") or symbol,
                price=current, previous_close=prior, change_pct=(current / prior - 1) * 100,
                currency=market_currency(symbol), quote_currency=currency,
                volume=meta.get("regularMarketVolume") or last.get("volume"), open=last.get("open"),
                high=last.get("high"), low=last.get("low"), source="yahoo", source_url=regional_source(symbol),
                as_of=stamp.isoformat(), received_at=now().isoformat())
