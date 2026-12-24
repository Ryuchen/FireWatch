"""Multi-provider market data adapters: capability registry, rate gates and fallback chains.

Public channels are enabled by default. A deployment can register a licensed adapter
after loading its own credentials on the server. Every result
records the provider that produced it so the workbench can show provenance and degradation.
"""

import asyncio
from dataclasses import dataclass
from datetime import datetime, timezone
from math import isfinite
import re
from time import monotonic

import httpx

from firewatch_akshare import akshare_bars
from firewatch_apilot import apilot_bars
from firewatch_baostock import baostock_bars
from firewatch_coingecko import coingecko_bars
from firewatch_fred import fred_bars
from firewatch_yfinance import yfinance_bars
from firewatch_breaker import CircuitOpenError, breaker_for
from firewatch_config import provider_priority
from firewatch_regional import REGIONAL_MARKETS
from firewatch_retry import with_retry
from firewatch_sources import CN, HK, cnkey, exchange_timezone, market_for, fetch_quotes, tencent_code
from firewatch_sources import volume_lot_shares

SINA_QUOTE = "https://hq.sinajs.cn/list="
SINA_REFERER = "https://finance.sina.com.cn/"
SINA_DAILY = "https://money.finance.sina.com.cn/quotes_service/api/json_v2.php/CN_MarketData.getKLineData"
EM_LIST = "https://push2.eastmoney.com/api/qt/ulist.np/get"
EM_KLINE = "https://push2his.eastmoney.com/api/qt/stock/kline/get"
EM_TRENDS = "https://push2his.eastmoney.com/api/qt/stock/trends2/get"
EM_REFERER = "https://quote.eastmoney.com/"
EM_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"
YAHOO_CHART = "https://query1.finance.yahoo.com/v8/finance/chart/"
# Yahoo's edge 429s the python-httpx default UA and browser-claiming Chrome strings from this
# network but serves declared-tool UAs beginning "Mozilla/5.0" (verified 2026-12-07: the
# FireWatch UA answered 200 on 20 rapid hits; python-httpx 429 even after 60s of quiet).
YAHOO_UA = "Mozilla/5.0 FireWatch/1.0"

RETRY_STATUS = frozenset({429, 500, 502, 503, 504})
BLOCKED_STATUS = frozenset({401, 403, 408})
TENCENT_BAR_LIMIT = 640


@dataclass(frozen=True)
class Capability:
    name: str
    markets: frozenset
    history: str
    realtime: str
    delay_seconds: int
    weight: int


@dataclass(frozen=True)
class ProviderSpec:
    id: str
    name: str
    license: str
    official: bool
    requires_key: bool
    rate_limit: float
    burst: int
    capabilities: tuple

    def supports(self, capability, market):
        for item in self.capabilities:
            if item.name == capability and market in item.markets:
                return item
        return None


ALL_MARKETS = frozenset({"CN", "HK", "US", "JP", "KR", "SG"})
CAPS = {
    "quote": lambda markets, delay=0: Capability("quote", markets, "session", "poll", delay, 1),
    "bars": lambda markets, history: Capability("bars", markets, history, "none", 0, 1),
    "intraday": lambda markets: Capability("intraday", markets, "session", "poll", 0, 1),
    "fundamentals": lambda markets: Capability("fundamentals", markets, "quarterly", "none", 0, 1),
    "disclosures": lambda markets: Capability("disclosures", markets, "recent", "none", 0, 1),
    "pool": lambda markets: Capability("pool", markets, "session", "poll", 0, 1),
    "constituents": lambda markets, history: Capability("constituents", markets, history, "none", 0, 1),
}

PROVIDERS = {
    "tencent": ProviderSpec("tencent", "腾讯财经", "公开接口", False, False, 6.0, 12, (
        CAPS["quote"](ALL_MARKETS), CAPS["bars"](ALL_MARKETS, "2y"),
        # mkline codes CN/HK; LINE_URL minute/query also codes us* symbols (probe-verified).
        CAPS["intraday"](frozenset({"CN", "HK", "US"})))),
    "eastmoney": ProviderSpec("eastmoney", "东方财富", "公开接口", False, False, 3.0, 3, (
        CAPS["quote"](frozenset({"CN", "HK"})), CAPS["bars"](frozenset({"CN", "HK"}), "full"),
        CAPS["intraday"](frozenset({"CN"})), CAPS["fundamentals"](frozenset({"CN"})),
        CAPS["pool"](frozenset({"CN"})))),
    # Sina also backs the fundamentals fallback: its financial guide line (gb18030 HTML,
    # ratios per report period) is parsed in firewatch_financial_series.sina_series.
    "sina": ProviderSpec("sina", "新浪财经", "公开接口", False, False, 4.0, 8, (
        CAPS["quote"](frozenset({"CN", "HK"})), CAPS["bars"](frozenset({"CN"}), "full"),
        CAPS["intraday"](frozenset({"CN"})), CAPS["constituents"](frozenset({"CN"}), "recent"),
        CAPS["fundamentals"](frozenset({"CN"})),)),
    # Baostock serves sh/sz daily bars over its own TCP protocol (firewatch_baostock speaks
    # the wire format without pandas); anonymous login, share-count volumes, native qfq.
    # BJ codes are rejected, so the channel guards sh/sz and the spec stays CN-only.
    "baostock": ProviderSpec("baostock", "Baostock", "公开接口", False, False, 2.0, 4, (
        CAPS["bars"](frozenset({"CN"}), "full"),)),
    # AkShare is an open-source Python library exposing free A-share daily bars (native qfq).
    "akshare": ProviderSpec("akshare", "AkShare", "开源接口", False, False, 2.0, 4, (
        CAPS["bars"](frozenset({"CN"}), "full"),)),
    # SEC answers only to a declared tool user agent; extra browser headers get a 403 block page.
    "edgar": ProviderSpec("edgar", "SEC EDGAR", "美国官方披露", True, False, 2.0, 4, (
        CAPS["disclosures"](frozenset({"US"})),)),
    # cninfo is the Shenzhen exchange disclosure channel; the route calls it directly today.
    "cninfo": ProviderSpec("cninfo", "巨潮资讯", "交易所官方披露", True, False, 3.0, 6, (
        CAPS["disclosures"](frozenset({"CN"})),)),
    # HKEXnews needs a browser UA plus a Referer, answers ~2.8s per request, and caps every page at 100 rows.
    "hkex": ProviderSpec("hkex", "披露易 HKEXnews", "交易所官方披露", True, False, 0.4, 2, (
        CAPS["disclosures"](frozenset({"HK"})), CAPS["constituents"](frozenset({"HK"}), "daily"),)),
    # CSI publishes index metadata and the top ten weights only; the full board needs a licence.
    "csindex": ProviderSpec("csindex", "中证指数", "指数公司官方", True, False, 1.0, 3, (
        CAPS["constituents"](frozenset({"CN"}), "monthly"),)),
    # Nasdaq's list endpoint is served by Akamai and is slow; it answers our HTTP/1.1 client, not HTTP/2.
    "nasdaq": ProviderSpec("nasdaq", "Nasdaq", "交易所官方榜单", True, False, 0.2, 2, (
        CAPS["constituents"](frozenset({"US"}), "daily"),)),
    "yahoo": ProviderSpec("yahoo", "Yahoo Finance", "公开接口", False, False, 2.0, 4, (
        CAPS["quote"](frozenset({"US", "HK", "JP", "KR", "SG"}), 15), CAPS["bars"](ALL_MARKETS, "20y"),
        CAPS["intraday"](frozenset({"US", "HK"})))),
    # yfinance wraps Yahoo Finance with a stable local caching layer and native qfq support.
    "yfinance": ProviderSpec("yfinance", "yfinance", "开源接口", False, False, 1.5, 4, (
        CAPS["bars"](frozenset({"US", "HK", "JP", "KR", "SG", "CN"}), "20y"),)),
    # CoinGecko serves free cryptocurrency spot OHLC.  It is gated on crypto-looking symbols.
    "coingecko": ProviderSpec("coingecko", "CoinGecko", "公开接口", False, False, 1.0, 3, (
        CAPS["bars"](frozenset({"US"}), "1y"),)),
    # FRED serves free U.S. macroeconomic time-series observations for FRED:<series_id> symbols.
    # The API key itself is free; deployments must set FRED_API_KEY.
    "fred": ProviderSpec("fred", "FRED", "公开接口", True, False, 1.0, 3, (
        CAPS["bars"](ALL_MARKETS, "20y"),)),
    # AlphaPilot/apilot serves free split-adjusted daily/hourly bars for US stocks, A-shares and
    # crypto perpetuals.  It is an optional dependency; the adapter degrades gracefully when absent.
    "apilot": ProviderSpec("apilot", "AlphaPilot/apilot", "公开数据目录", False, False, 1.0, 2, (
        CAPS["bars"](frozenset({"US", "CN"}), "10y"),)),
}

# Quotes and fundamentals walk ranked chains. Charts try the Tencent endpoint,
# then all non-Tencent adapters in priority order, irrespective of Tencent's rank.
CHAIN = {
    # Eastmoney's quote endpoint answers curl but drops httpx connections, so the verified Sina
    # feed comes first and Eastmoney stays a last resort.
    ("quote", "CN"): ("tencent", "sina", "eastmoney"),
    ("quote", "HK"): ("tencent", "sina", "eastmoney"),
    ("quote", "US"): ("tencent", "yahoo"),
    ("quote", "JP"): ("tencent", "yahoo"),
    ("quote", "KR"): ("tencent", "yahoo"),
    ("quote", "SG"): ("yahoo",),
    # Baostock is the last-resort CN bars fallback: the wire protocol is the most fragile
    # channel, but besides eastmoney it is a native qfq source. AkShare sits in the middle as a
    # free, stable, native-qfq A-share source.
    ("bars", "CN"): ("tencent", "eastmoney", "sina", "akshare", "baostock", "apilot", "yfinance", "fred"),
    ("bars", "HK"): ("tencent", "eastmoney", "yahoo", "yfinance", "fred"),
    ("bars", "US"): ("tencent", "yahoo", "apilot", "yfinance", "coingecko", "fred"),
    ("bars", "JP"): ("tencent", "yahoo", "yfinance", "fred"),
    ("bars", "KR"): ("tencent", "yahoo", "yfinance", "fred"),
    ("bars", "SG"): ("tencent", "yahoo", "yfinance", "fred"),
    ("intraday", "CN"): ("tencent", "sina", "eastmoney"),
    ("intraday", "HK"): ("tencent", "yahoo"),
    # US intraday: tencent's LINE_URL is the _get primary; minute_fallback walks [1:], so
    # a yahoo-only chain meant m15/m30/m60 always came back empty.
    ("intraday", "US"): ("tencent", "yahoo"),
    # The fundamentals fallback lives in financial_series (data centre → sina guide line);
    # the chain entry keeps the registry honest about who can answer CN fundamentals.
    ("fundamentals", "CN"): ("eastmoney", "sina"),
    ("pool", "CN"): ("eastmoney",),
    ("disclosures", "CN"): ("cninfo",),
    ("disclosures", "US"): ("edgar",),
    ("disclosures", "HK"): ("hkex",),
    ("constituents", "CN"): ("sina", "csindex"),
    ("constituents", "US"): ("nasdaq",),
    ("constituents", "HK"): ("hkex",),
}


def chain_for(capability, market, preferred=None):
    """Providers worth trying, primary first. Unknown markets fall back to the CN chain.

    FIREWATCH_PRIORITY_<PROVIDER> retunes the order without a code change (see firewatch_config).
    When ``preferred`` is given and it exists in the chain, it is tried first.
    """
    chain = CHAIN.get((capability, market), CHAIN.get((capability, "CN"), ("tencent",)))
    chain = tuple(sorted(dict.fromkeys(chain), key=provider_priority))
    if preferred and preferred in chain:
        return (preferred,) + tuple(p for p in chain if p != preferred)
    return chain


class RateGate:
    """Per-provider token bucket plus a cooldown after a provider blocks or throttles us."""

    def __init__(self, rate, burst):
        self.rate = rate
        self.burst = burst
        self.tokens = float(burst)
        self.refill = monotonic()
        self.cooldown = 0.0
        self.lock = asyncio.Lock()

    async def acquire(self):
        async with self.lock:
            now = monotonic()
            if now < self.cooldown:
                raise ValueError("Provider cooling down")
            self.tokens = min(self.burst, self.tokens + (now - self.refill) * self.rate)
            self.refill = now
            if self.tokens < 1:
                await asyncio.sleep((1 - self.tokens) / self.rate)
                self.tokens = 0.0
                self.refill = monotonic()
            else:
                self.tokens -= 1

    def penalize(self, seconds):
        self.cooldown = max(self.cooldown, monotonic() + seconds)

    def ready(self):
        return monotonic() >= self.cooldown


GATES = {spec.id: RateGate(spec.rate_limit, spec.burst) for spec in PROVIDERS.values()}


def classify(exc):
    """Split failures into retryable transport trouble, provider blocking, and schema drift."""
    if isinstance(exc, httpx.HTTPStatusError):
        code = exc.response.status_code
        if code in BLOCKED_STATUS or "cf-mitigated" in exc.response.headers:
            return "blocked"
        if code in RETRY_STATUS:
            return "retry"
        return "schema"
    if isinstance(exc, (httpx.HTTPError, asyncio.TimeoutError)):
        return "retry"
    return "schema"


PROTOCOL_RETRY_DELAY = 0.25   # seconds between RST retries: long enough to leave a burst window


async def request_with_retry(client, method, url, *, params=None, data=None, headers=None, timeout=None,
                             attempts=2):
    """Eastmoney's push2his RSTs roughly half of fresh connections (RemoteProtocolError).

    One warm retry rides a live connection or a later sampling window through; the breaker sees
    only the final outcome, so a flaky-but-alive channel does not open the circuit.
    """
    async def op():
        # Passing timeout=None explicitly disables the HTTP client's own deadline.
        options = {} if timeout is None else {"timeout": timeout}
        return await client.request(method, url, params=params, data=data, headers=headers, **options)

    return await with_retry(op, attempts=attempts, delay=PROTOCOL_RETRY_DELAY)


async def call(client, provider, url, params=None, *, headers=None, method="GET", data=None, timeout=None):
    breaker = breaker_for(provider)
    if breaker.is_open():
        # ValueError keeps every chain loop's fall-through intact; raised before the gate so
        # an open circuit also skips the rate-gate sleep.
        raise CircuitOpenError(provider)
    gate = GATES.get(provider)
    if gate:
        await gate.acquire()
    try:
        response = await request_with_retry(client, method, url, params=params, data=data,
                                            headers=headers, timeout=timeout)
        response.raise_for_status()
        if "cf-mitigated" in response.headers:
            raise httpx.HTTPStatusError("Cloudflare challenge", request=response.request, response=response)
    except Exception as exc:
        breaker.record_failure()
        if gate and isinstance(exc, httpx.HTTPStatusError):
            kind = classify(exc)
            if kind == "blocked" or exc.response.status_code == 429:
                gate.penalize(30 if kind == "blocked" else 10)
        raise
    breaker.record_success()
    return response


def number(value):
    try:
        result = float(value)
    except (TypeError, ValueError, OverflowError):
        return None
    return result if isfinite(result) else None


def sina_code(symbol):
    if cnkey(symbol):
        return symbol
    if symbol.endswith(".HK"):
        head = symbol.split(".")[0]
        try:
            return "hk" + str(int(head)).zfill(5)
        except ValueError:
            # Sina carries the Hong Kong indices under their ticker (`hkHSI`, `hkHSCEI`).
            return "hk" + head.upper() if head.isalpha() else None
    return None


def parse_sina(raw, wanted):
    """Sina quote rows, verified against live payloads.

    Mainland: name, open, previous, price, high, low, bid, ask, volume (shares), amount,
    five bid/ask pairs, date, time. Hong Kong: english name, chinese name, open, previous,
    high, low, price, change, change pct, bid, ask, amount, volume (shares), ..., date, time.
    """
    codes = {}
    for symbol in wanted:
        code = sina_code(symbol)
        if code:
            codes[code] = symbol
    out = {}
    for code, data in re.findall(r'(?:hq_str_|v_)([a-zA-Z0-9]+)="([^"]*)"', raw):
        symbol = codes.get(code)
        if not symbol:
            continue
        fields = data.split(",")
        mainland = cnkey(symbol)
        try:
            if mainland:
                price, previous = float(fields[3]), float(fields[2])
                size, amount = int(float(fields[8])), number(fields[9])
                stamp = datetime.strptime(fields[30] + " " + fields[31], "%Y-%m-%d %H:%M:%S").replace(tzinfo=CN)
                name, opening, high, low = fields[0], number(fields[1]), number(fields[4]), number(fields[5])
                currency = "CNY"
            else:
                price, previous = float(fields[6]), float(fields[3])
                size, amount = int(float(fields[12])), number(fields[11])
                stamp = datetime.strptime(fields[17] + " " + fields[18], "%Y/%m/%d %H:%M").replace(tzinfo=HK)
                name, opening, high, low = fields[1], number(fields[2]), number(fields[4]), number(fields[5])
                currency = "HKD"
            if not all(isfinite(value) for value in (price, previous)) or min(price, previous) <= 0 or size < 0:
                continue
            out[symbol] = {
                "symbol": symbol, "name": name or symbol,
                "price": price, "previous_close": previous,
                "change_pct": (price / previous - 1) * 100, "volume": size,
                "currency": currency, "quote_currency": currency,
                "source": "sina", "source_url": SINA_QUOTE + code,
                "as_of": stamp.astimezone(timezone.utc).isoformat(),
                "feed_delay_seconds": 0, "confidence": "medium",
                "open": opening, "high": high, "low": low, "turnover_amount": amount,
            }
        except (ValueError, IndexError, OverflowError):
            continue
    return out


async def sina_quotes(client, symbols):
    codes = [sina_code(symbol) for symbol in symbols if sina_code(symbol)]
    if not codes:
        return {}
    response = await call(client, "sina", SINA_QUOTE + ",".join(sorted(codes)), headers={"Referer": SINA_REFERER})
    return parse_sina(response.content.decode("gb18030", errors="replace"), symbols)


def em_secid(symbol):
    if symbol.startswith("sh"):
        return "1." + symbol[2:]
    if symbol.startswith("sz"):
        return "0." + symbol[2:]
    if symbol.startswith("bj"):
        return "0." + symbol[2:]
    if symbol.endswith(".HK"):
        return "128." + symbol.split(".")[0].zfill(5)
    return None


EM_FIELDS = "f2,f3,f5,f6,f12,f13,f14,f15,f16,f17,f18,f20,f21,f124,f297"
EM_UT = "fa5fd1943c7b34063ba97b0210095135"


def parse_em_quotes(payload, wanted):
    """Eastmoney ulist.np rows with fltt=2: price, change pct, volume, amount in yuan.

    f124 is the feed timestamp. f297 alone identifies a session, never a live tick.
    Match the complete requested secid: market 0 serves both Shenzhen and Beijing.
    """
    out = {}
    requested = {em_secid(symbol): symbol for symbol in wanted}
    for row in (payload.get("data") or {}).get("diff") or []:
        code = str(row.get("f12") or "")
        market = str(row.get("f13", ""))
        if market == "128":
            code = code.zfill(5)
        key = requested.get(f"{market}.{code}")
        if not key:
            continue
        stamp = None
        try:
            if row.get("f124"):
                stamp = datetime.fromtimestamp(int(row["f124"]), timezone.utc)
            elif row.get("f297"):
                stamp = datetime.strptime(str(row["f297"]), "%Y%m%d").replace(tzinfo=exchange_timezone(key))
        except (ValueError, TypeError, OverflowError, OSError):
            continue
        price, previous = number(row.get("f2")), number(row.get("f18"))
        volume = number(row.get("f5"))
        if price is None or previous is None or min(price, previous) <= 0 or volume is None or volume < 0:
            continue
        currency = "CNY" if cnkey(key) else "HKD"
        out[key] = {
            "symbol": key, "name": str(row.get("f14") or key),
            "price": price, "previous_close": previous,
            "change_pct": number(row.get("f3")) or (price / previous - 1) * 100,
            "volume": volume * (100 if cnkey(key) else 1),
            "currency": currency, "quote_currency": currency,
            "source": "eastmoney", "source_url": EM_LIST,
            "as_of": stamp.astimezone(timezone.utc).isoformat() if stamp else None,
            "timestamp_verified": bool(row.get("f124")),
            "feed_delay_seconds": 0, "confidence": "medium",
            "open": number(row.get("f17")), "high": number(row.get("f15")), "low": number(row.get("f16")),
            "turnover_amount": number(row.get("f6")), "market_cap": number(row.get("f20")),
            "float_cap": number(row.get("f21")),
        }
    return out


async def eastmoney_quotes(client, symbols):
    secids = [secid for symbol in symbols if (secid := em_secid(symbol))]
    if not secids:
        return {}
    response = await call(client, "eastmoney", EM_LIST,
                          params={"ut": EM_UT, "fltt": 2, "invt": 2, "secids": ",".join(secids),
                                  "fields": EM_FIELDS},
                          headers={"Referer": EM_REFERER, "User-Agent": EM_UA, "Accept": "application/json"})
    return parse_em_quotes(response.json(), symbols)


def yahoo_symbol(symbol):
    """Yahoo ticker for our canonical symbols; mainland A shares use the SS/SZ suffix."""
    if cnkey(symbol):
        return symbol[2:] + (".SS" if symbol.startswith("sh") else ".SZ")
    if symbol.endswith(".HK"):
        return symbol.split(".")[0].zfill(4) + ".HK"
    if symbol in REGIONAL_MARKETS or symbol.endswith(".SI"):
        return symbol
    return symbol


def parse_yahoo_bars(payload, symbol, cutoff):
    """Yahoo chart rows are unix timestamps in the exchange timezone; volumes are shares."""
    data = (payload.get("chart") or {}).get("result") or []
    if not data:
        return [], None
    result = data[0]
    meta = result.get("meta") or {}
    stamps = result.get("timestamp") or []
    indicators = result.get("indicators") or {}
    quote = (indicators.get("quote") or [{}])[0] or {}
    # Yahoo reports volumes as a bare array in its own indicator block; some mirrors fold them into quote.
    blocks = indicators.get("volume") or []
    volume_block = blocks[0] if blocks else None
    zone = exchange_timezone(symbol)
    rows = {}
    for index, stamp in enumerate(stamps):
        fields = {key: (quote.get(key) or [None])[index] if isinstance(quote.get(key), list) else None
                  for key in ("open", "high", "low", "close")}
        raw_volume = quote.get("volume") if isinstance(quote.get("volume"), list) else volume_block
        fields["volume"] = (raw_volume or [None])[index] if isinstance(raw_volume, list) else None
        if any(fields[key] is None for key in ("open", "high", "low", "close")):
            continue
        if fields["volume"] is None or not all(isfinite(value) for value in fields.values()):
            continue
        at = datetime.fromtimestamp(stamp, zone)
        if at > cutoff:
            continue
        if min(fields["open"], fields["low"], fields["close"]) <= 0 or fields["volume"] is None or fields["volume"] < 0:
            continue
        rows[at] = dict(time=at.isoformat(), open=fields["open"], high=fields["high"],
                        low=fields["low"], close=fields["close"], volume=float(fields["volume"]))
    return [rows[key] for key in sorted(rows)], meta.get("chartPreviousClose") or meta.get("regularMarketPrice")


async def yahoo_minutes(client, symbol, cutoff):
    """Yahoo keeps about a month of minute bars; our minute view only needs close and volume per bar."""
    if market_for(symbol) not in {"US", "HK"}:
        return [], None, None
    url = YAHOO_CHART + yahoo_symbol(symbol)
    response = await call(client, "yahoo", url,
                          params={"range": "1month", "interval": "1m", "includePrePost": "false"},
                          headers={"User-Agent": YAHOO_UA})
    rows, previous = parse_yahoo_bars(response.json(), symbol, cutoff)
    return [dict(time=datetime.fromisoformat(row["time"]).isoformat(timespec="minutes"),
                 close=row["close"], volume=row["volume"]) for row in rows], previous, url


async def yahoo_bars(client, symbol, period, adjustment, cutoff, range_name="5y", interval="1d"):
    if adjustment != "raw":
        return [], None, None
    response = await call(client, "yahoo", YAHOO_CHART + yahoo_symbol(symbol),
                          params={"range": range_name, "interval": interval, "includePrePost": "false"},
                          headers={"User-Agent": YAHOO_UA})
    rows, price = parse_yahoo_bars(response.json(), symbol, cutoff)
    return rows, "raw", YAHOO_CHART + yahoo_symbol(symbol)


def parse_yahoo_quote(payload, symbol):
    """Yahoo's chart meta is the quote: price, previous close and a unix stamp in exchange time.

    The endpoint has no batch form, so each symbol is a request of its own, which the Yahoo gate
    throttles. Its rows carry the fifteen-second lag Yahoo declares, so the workbench can say so.
    """
    result = (payload.get("chart") or {}).get("result") or []
    if not result:
        return None
    meta = result[0].get("meta") or {}
    price = number(meta.get("regularMarketPrice"))
    previous = number(meta.get("regularMarketPreviousClose") or meta.get("chartPreviousClose"))
    stamp = number(meta.get("regularMarketTime"))
    if None in (price, previous, stamp) or min(price, previous) <= 0:
        return None
    quote = ((result[0].get("indicators") or {}).get("quote") or [{}])[0]
    volumes = quote.get("volume") or []
    volume = volumes[-1] if volumes else None
    at = datetime.fromtimestamp(stamp, exchange_timezone(symbol))
    return {"symbol": symbol, "name": meta.get("longName") or meta.get("shortName") or symbol,
            "price": price, "previous_close": previous,
            "change_pct": (price / previous - 1) * 100,
            "volume": int(volume) if volume is not None else None,
            "currency": meta.get("currency") or "USD", "quote_currency": meta.get("quoteCurrency") or "USD",
            "source": "yahoo", "source_url": YAHOO_CHART + yahoo_symbol(symbol),
            "as_of": at.astimezone(timezone.utc).isoformat(),
            "feed_delay_seconds": feed_delay("yahoo", market_for(symbol)),
            "confidence": "medium",
            "open": number(meta.get("regularMarketOpen")),
            "high": number(meta.get("regularMarketDayHigh")),
            "low": number(meta.get("regularMarketDayLow")),
            "turnover_amount": None}


async def yahoo_quotes(client, symbols):
    """One chart request per symbol; Yahoo's quote endpoint has no batch form."""
    out = {}
    for symbol in symbols:
        ticker = yahoo_symbol(symbol)
        if not ticker:
            continue
        response = await call(client, "yahoo", YAHOO_CHART + ticker, params={"range": "1d", "interval": "1m"},
                              headers={"User-Agent": YAHOO_UA})
        row = parse_yahoo_quote(response.json(), symbol)
        if row is not None:
            out[symbol] = row
    return out


def parse_sina_bars(text, symbol, cutoff):
    """Sina kline rows are unadjusted: {day, open, high, low, close, volume}; A-share volume is share count."""
    zone = exchange_timezone(symbol)
    rows = {}
    try:
        payload = json_loads(text)
    except ValueError:
        return []
    for row in payload or []:
        try:
            at = datetime.fromisoformat(str(row["day"])).replace(tzinfo=zone)
            fields = [float(row[key]) for key in ("open", "high", "low", "close", "volume")]
        except (KeyError, TypeError, ValueError):
            continue
        if not all(isfinite(value) for value in fields) or min(fields[0], fields[2], fields[3]) <= 0:
            continue
        if at > cutoff:
            continue
        rows[at] = dict(time=at.isoformat(), open=fields[0], high=fields[1], low=fields[2],
                        close=fields[3], volume=fields[4])
    return [rows[key] for key in sorted(rows)]


def json_loads(text):
    """Sina returns bare JSON-ish objects without quotes on keys; normalise the loose subset."""
    cleaned = re.sub(r"([{,])([A-Za-z_][A-Za-z0-9_]*)\s*:", r'\1"\2":', text.strip())
    import json
    return json.loads(cleaned)


async def sina_bars(client, symbol, period, adjustment, cutoff, limit=1023):
    if not cnkey(symbol) or adjustment != "raw":
        return [], None, None
    scale = {"day": 240, "week": 240, "month": 240, "m15": 15, "m30": 30, "m60": 60}.get(period)
    if scale is None:
        return [], None, None
    response = await call(client, "sina", SINA_DAILY,
                          params={"symbol": symbol, "scale": scale, "ma": "no", "datalen": limit})
    rows = parse_sina_bars(response.text, symbol, cutoff)
    return rows, "raw", SINA_DAILY + "?symbol=" + symbol


EM_KLT = {"day": 101, "week": 102, "month": 103, "m15": 6, "m30": 11, "m60": 60}


def parse_em_bars(payload, symbol, cutoff):
    """Eastmoney kline rows: date, open, close, high, low, volume, amount, ... (fltt=2 floats)."""
    zone = exchange_timezone(symbol)
    rows = {}
    for line in ((payload.get("data") or {}).get("klines") or []):
        parts = str(line).split(",")
        if len(parts) < 7:
            continue
        try:
            at = datetime.fromisoformat(parts[0])
            if at.tzinfo is None:
                at = at.replace(tzinfo=zone if len(parts[0]) == 10 else CN)
            opening, close, high, low = (float(parts[i]) for i in (1, 2, 3, 4))
            volume, amount = float(parts[5]), float(parts[6])
        except (TypeError, ValueError):
            continue
        if not all(isfinite(value) for value in (opening, close, high, low, volume)):
            continue
        if min(opening, low, close) <= 0 or low > min(opening, close) or high < max(opening, close) or volume < 0:
            continue
        if at > cutoff:
            continue
        rows[at] = dict(time=at.isoformat(), open=opening, high=high, low=low, close=close,
                        volume=volume * (100 if cnkey(symbol) else 1), amount=amount)
    return [rows[key] for key in sorted(rows)]


async def eastmoney_bars(client, symbol, period, adjustment, cutoff, limit=3000):
    secid = em_secid(symbol)
    klt = EM_KLT.get(period)
    if not secid or klt is None:
        return [], None, None
    params = {"secid": secid, "klt": klt, "fqt": {"raw": 0, "qfq": 1}.get(adjustment, 1),
              "beg": 0, "end": cutoff.strftime("%Y%m%d"), "limit": limit,
              "fields1": "f1,f2,f3,f4,f5,f6", "fields2": "f51,f52,f53,f54,f55,f56,f57,f58"}
    response = await call(client, "eastmoney", EM_KLINE, params=params,
                          headers={"Referer": EM_REFERER, "User-Agent": EM_UA})
    rows = parse_em_bars(response.json(), symbol, cutoff)
    return rows, adjustment, EM_KLINE + "?secid=" + secid


async def eastmoney_intraday(client, symbol, cutoff):
    secid = em_secid(symbol)
    if not secid or not cnkey(symbol):
        return [], None, None
    params = {"secid": secid, "fields2": "f51,f52,f53,f54,f55,f56,f57,f58", "iscr": 0, "indicators": "KDJ,MACD"}
    response = await call(client, "eastmoney", EM_TRENDS, params=params,
                          headers={"Referer": EM_REFERER, "User-Agent": EM_UA})
    data = (response.json().get("data") or {})
    zone = exchange_timezone(symbol)
    rows = {}
    for line in data.get("klines") or []:
        parts = str(line).split(",")
        if len(parts) < 6:
            continue
        try:
            at = datetime.strptime(parts[0], "%Y-%m-%d %H:%M").replace(tzinfo=zone)
            price, volume = float(parts[2]), float(parts[5])
        except (TypeError, ValueError):
            continue
        if price <= 0 or not isfinite(volume) or volume < 0 or at > cutoff:
            continue
        rows[at] = dict(time=at.isoformat(timespec="minutes"), close=price, volume=volume * (100 if cnkey(symbol) else 1))
    return [rows[key] for key in sorted(rows)], number(data.get("preClose")), EM_TRENDS + "?secid=" + secid


QUOTE_CHANNELS = {"tencent": fetch_quotes, "sina": sina_quotes, "eastmoney": eastmoney_quotes,
                  "yahoo": yahoo_quotes}
BAR_CHANNELS = {"eastmoney": eastmoney_bars, "sina": sina_bars, "yahoo": yahoo_bars,
                "baostock": baostock_bars, "apilot": apilot_bars, "akshare": akshare_bars,
                "yfinance": yfinance_bars, "coingecko": coingecko_bars, "fred": fred_bars}
SINA_MINUTE_URL = "https://quotes.sina.cn/cn/api/json_v2.php/CN_MarketData.getKLineData"
TENCENT_MKLINE_URL = "https://ifzq.gtimg.cn/appstock/app/kline/mkline"


def parse_tencent_m1_intraday(payload, symbol, cutoff):
    """Latest-session 1-minute closes from Tencent mkline m1 (ifzq.gtimg.cn host)."""
    code = tencent_code(symbol)
    node = ((payload.get("data") or {}).get(code) or {}) if code else {}
    zone = exchange_timezone(symbol)
    by_time = {}
    for raw in node.get("m1") or []:
        if len(raw) < 6:
            continue
        try:
            at = datetime.strptime(str(raw[0]), "%Y%m%d%H%M").replace(tzinfo=zone)
            close = float(raw[2])
            volume = float(raw[5]) * volume_lot_shares(symbol)
        except (TypeError, ValueError):
            continue
        if close <= 0 or not isfinite(volume) or volume < 0 or at > cutoff:
            continue
        by_time[at] = dict(time=at.isoformat(timespec="minutes"), close=close, volume=volume)
    if not by_time:
        return [], number(node.get("prec")), None
    latest_date = max(at.date() for at in by_time)
    day_rows = [by_time[at] for at in sorted(by_time) if at.date() == latest_date]
    prev_closes = [by_time[at]["close"] for at in sorted(by_time) if at.date() < latest_date]
    previous = number(node.get("prec")) or (prev_closes[-1] if prev_closes else None)
    url = f"{TENCENT_MKLINE_URL}?param={code},m1,,320"
    return day_rows, previous, url


async def tencent_m1_intraday(client, symbol, cutoff):
    code = tencent_code(symbol)
    if not code or not cnkey(symbol):
        return [], None, None
    response = await call(client, "tencent", TENCENT_MKLINE_URL, params={"param": f"{code},m1,,320"})
    rows, previous, url = parse_tencent_m1_intraday(response.json(), symbol, cutoff)
    return rows, previous, url


def parse_sina_intraday(text, symbol, cutoff):
    """Latest-session 1-minute closes with VWAP avg_price from Sina scale=1 bars."""
    payload = json_loads(text) or []
    zone = exchange_timezone(symbol)
    by_time = {}
    raw_by_time = {}
    for row in payload:
        try:
            at = datetime.fromisoformat(str(row["day"])).replace(tzinfo=zone)
            close = float(row["close"])
            volume = float(row["volume"])
            amount = float(row.get("amount") or 0)
        except (KeyError, TypeError, ValueError):
            continue
        if close <= 0 or not isfinite(volume) or volume < 0 or at > cutoff:
            continue
        item = dict(time=at.isoformat(timespec="minutes"), close=close, volume=volume)
        if amount > 0 and volume > 0:
            item["avg_price"] = amount / volume
        by_time[at] = item
        raw_by_time[at] = close
    if not by_time:
        return [], None, None
    latest_date = max(at.date() for at in by_time)
    day_rows = [by_time[at] for at in sorted(by_time) if at.date() == latest_date]
    prev_closes = [raw_by_time[at] for at in sorted(raw_by_time) if at.date() < latest_date]
    previous = prev_closes[-1] if prev_closes else None
    return day_rows, previous, SINA_MINUTE_URL + f"?symbol={symbol}&scale=1"


async def sina_intraday(client, symbol, cutoff):
    if not cnkey(symbol):
        return [], None, None
    response = await call(client, "sina", SINA_MINUTE_URL,
                          params={"symbol": symbol, "scale": 1, "ma": "no", "datalen": 480},
                          headers={"Referer": "https://finance.sina.com.cn"})
    rows, previous, url = parse_sina_intraday(response.text, symbol, cutoff)
    return rows, previous, url


INTRADAY_CHANNELS = {"tencent": tencent_m1_intraday, "sina": sina_intraday,
                     "eastmoney": eastmoney_intraday, "yahoo": yahoo_minutes}


FINANCIAL_CHANNELS = {}


def register_cn_provider(spec, *, quotes=None, bars=None, fundamentals=None):
    """Install a server-side licensed adapter before startup. Credentials stay in the adapter."""
    channels = (("quote", QUOTE_CHANNELS, quotes), ("bars", BAR_CHANNELS, bars),
                ("fundamentals", FINANCIAL_CHANNELS, fundamentals))
    if (not spec.requires_key or not re.fullmatch(r"[a-z][a-z0-9_]{1,39}", spec.id)
            or spec.id in PROVIDERS or spec.rate_limit <= 0 or spec.burst < 1):
        raise ValueError("Invalid or duplicate licensed provider")
    enabled = [(name, registry, fetch) for name, registry, fetch in channels if fetch is not None]
    if not enabled or any(not callable(fetch) or not spec.supports(name, "CN") for name, _, fetch in enabled):
        raise ValueError("Declare the CN capability of each adapter")
    PROVIDERS[spec.id] = spec
    GATES[spec.id] = RateGate(spec.rate_limit, spec.burst)
    for name, registry, fetch in enabled:
        registry[spec.id] = fetch
        CHAIN[name, "CN"] = (*CHAIN[name, "CN"], spec.id)


def feed_delay(provider, market="CN", capability="quote"):
    """The lag this provider declares for the capability, so a fallback stamp can be labelled honestly."""
    spec = PROVIDERS.get(provider)
    item = spec.supports(capability, market) if spec else None
    return item.delay_seconds if item else 0


QUALITY_FIELDS = ("price", "previous_close", "open", "high", "low", "volume")


def stamp_quote_quality(quote, symbol):
    """The dsa-style quality pair, additive: what the row is missing and how fresh its source declares itself.

    ``Market.remember`` stamps every row entering the store — worker chain, regional snapshots and
    the bus's ``r_`` ticks — so the workbench always sees the same shape. ``delayed`` outranks
    ``partial``: a declared lag is a property of the source, missing fields a property of the row.
    """
    missing = [name for name in QUALITY_FIELDS if quote.get(name) is None]
    delay = feed_delay(quote.get("source", ""), market_for(symbol))
    quote["missing_fields"] = missing
    quote["data_quality"] = "delayed" if delay > 0 else ("partial" if missing else "live")
    return quote


async def fetch_quotes_chain(client, symbols, report=None, *, at=None):
    """Fill missing symbols from their own provider chains.

    `report` receives one entry per provider that failed, so the workbench can show which channel
    degraded without pretending the tick feed is dead.
    """
    out = {}
    markets = {symbol: market_for(symbol) for symbol in symbols}
    # Resolve each market by rank, then batch symbols sharing a provider. A mixed
    # watchlist must not send an unsupported code to a different market's feed.
    chains = {s: chain_for("quote", market) for s, market in markets.items()}
    stamps = {}
    local = at.astimezone(CN) if at else None
    clock = local.hour * 60 + local.minute if local else 0
    checking = local and local.weekday() < 5 and (570 <= clock < 690 or 780 <= clock < 900)
    for rank in range(max(map(len, chains.values()), default=0)):
        batches = {}
        for symbol, chain in chains.items():
            lagging = checking and markets[symbol] == "CN" and symbol in stamps and (at - stamps[symbol]).total_seconds() > 60
            if (symbol not in out or lagging) and rank < len(chain):
                batches.setdefault(chain[rank], set()).add(symbol)
        for provider, missing in batches.items():
            fetcher = QUOTE_CHANNELS.get(provider)
            if fetcher is None:
                continue
            try:
                async with asyncio.timeout(4):
                    fetched = await fetcher(client, missing)
                if not isinstance(fetched, dict):
                    raise ValueError("Malformed quote batch")
            except (TimeoutError, httpx.HTTPError, ValueError, KeyError, TypeError, IndexError, AttributeError, OverflowError) as exc:
                if report is not None:
                    report[provider] = type(exc).__name__
                continue
            accepted = 0
            for symbol in missing:
                row = fetched.get(symbol)
                if not isinstance(row, dict) or row.get("symbol") != symbol or row.get("timestamp_verified") is False:
                    continue
                if not row.get("as_of") or not row.get("source") or (number(row.get("price")) or 0) <= 0:
                    continue
                try:
                    stamp = datetime.fromisoformat(row["as_of"])
                    if stamp.tzinfo is None or (stamp - (at or datetime.now(timezone.utc))).total_seconds() > 10:
                        continue
                except (TypeError, ValueError, OverflowError):
                    continue
                accepted += 1
                if symbol in stamps and stamps[symbol] >= stamp:
                    continue
                stamps[symbol] = stamp
                row["as_of"] = stamp.astimezone(timezone.utc).isoformat()
                row["channel"] = provider
                row["feed_delay_seconds"] = feed_delay(provider, markets[symbol])
                out[symbol] = row
            if report is not None:
                if accepted:
                    report.pop(provider, None)
                else:
                    report[provider] = "EmptyQuote"
    return out
