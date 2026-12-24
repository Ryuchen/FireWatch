"""Tencent Finance market data contract shared by quotes and research."""

import math
import re
from dataclasses import dataclass
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

CN = ZoneInfo("Asia/Shanghai")
HK = ZoneInfo("Asia/Hong_Kong")
NY = ZoneInfo("America/New_York")
UTC = timezone.utc
QUOTE_URL = "https://qt.gtimg.cn/q="
# 2026-12-07: the bare ifzq host started answering fqkline/get with a Tencent WAF 501 block page
# (waf.tencent.com/501page.html) after a warehouse-refill burst; the web host serves the same
# qfqday/day shapes untouched. mkline stays on the bare host — web.ifzq 301-redirects it.
DAILY_URL = "https://web.ifzq.gtimg.cn/appstock/app/fqkline/get"
MINUTE_URL = "https://ifzq.gtimg.cn/appstock/app/kline/mkline"
REGIONAL_INDEXES = {"N225.JP": "^N225", "NKVI.JP": "^NKVI.OS",
                    "KOSPI.KR": "^KS11", "KOSPI200.KR": "^KS200", "KOSDAQ.KR": "^KQ11",
                    "STI.SG": "^STI", "FSTM.SG": "FSTM.SI", "SGDOW.SG": "^SGDOW"}
HK_INDEXES = {"HSI.HK": "hkHSI", "HSCEI.HK": "hkHSCEI", "HSTECH.HK": "hkHSTECH"}
INDEX_SYMBOLS = frozenset({"sh000001", "sh000300", "sh000688", "sz399001", "sz399006", "sz399107",
                           "IXIC", "DJI", "INX", *HK_INDEXES, *REGIONAL_INDEXES})
MARKETS = {"CN": ("A 股", "CNY"), "US": ("美股", "USD"), "HK": ("港股", "HKD"),
           "JP": ("日经", "JPY"), "KR": ("韩国", "KRW"), "SG": ("新加坡", "SGD")}
MARKET_SUFFIXES = {"HK": "HK", "T": "JP", "JP": "JP", "KS": "KR", "KQ": "KR", "KN": "KR", "KR": "KR", "SI": "SG", "SG": "SG"}
MARKET_TIMEZONES = {"CN": CN, "HK": HK, "US": NY, "JP": ZoneInfo("Asia/Tokyo"),
                    "KR": ZoneInfo("Asia/Seoul"), "SG": ZoneInfo("Asia/Singapore")}


@dataclass(frozen=True)
class DataSources:
    provider: str = "tencent"
    quotes: bool = True
    daily: bool = True
    intraday: bool = True
    interval: int = 1

    @classmethod
    def parse(cls, value):
        if value is None:
            return cls()
        if not isinstance(value, dict) or value.keys() - {"provider", "quotes", "daily", "intraday", "interval"}:
            raise ValueError("Invalid source settings")
        result = cls(**value)
        if result.provider != "tencent":
            raise ValueError("Unsupported data provider")
        if any(type(flag) is not bool for flag in (result.quotes, result.daily, result.intraday)):
            raise ValueError("Invalid data channel")
        if type(result.interval) is not int or result.interval not in (1, 3, 5, 10):
            raise ValueError("Invalid quote interval")
        return result


def now():
    return datetime.now(UTC)


def normalize(value):
    if not isinstance(value, str):
        raise ValueError("Ticker must be a string")
    s = value.strip().upper()
    if s.startswith("FRED:") and re.fullmatch(r"FRED:[A-Z0-9_-]{1,20}", s):
        return s
    if re.fullmatch(r"FUT:HF_[A-Z]{1,6}", s) or re.fullmatch(r"FUT:[A-Z]{1,4}(\d{3,4}|0)", s):
        return s
    if re.fullmatch(r"CRYPTO:[A-Z0-9]{2,15}", s) or re.fullmatch(r"CMDTY:[A-Z]{2,16}", s):
        return s
    if s in INDEX_SYMBOLS:
        return s
    if s.lower() in INDEX_SYMBOLS:
        return s.lower()
    # Match CN stock codes (sh6*, sz0/3*, bj4/8/9*) and Shanghai / Shenzhen ETFs.
    match = re.fullmatch(r'(?:(SH|SZ|BJ))?([036489]\d{5}|(?:15|16|51|56|58)\d{4})(?:\.(SH|SZ|SS|BJ))?', s)
    if match:
        prefix, code, suffix = match.groups()
        if code[0] in "569" and not code.startswith("92"):
            market = "SH"
        elif code[0] in "489":
            market = "BJ"
        else:
            market = "SZ"
        if any(x.replace("SS", "SH") != market for x in (prefix, suffix) if x):
            raise ValueError("The ticker does not match the exchange")
        return market.lower() + code
    if re.fullmatch(r"\d{1,5}\.HK", s):
        return s.split(".")[0].zfill(4) + ".HK"
    if re.fullmatch(r"(?:\d{3}[0-9A-Z]|\d{5})\.T", s) or re.fullmatch(r"\d[0-9A-Z]{5}\.(KS|KQ|KN)", s):
        return s
    if re.fullmatch(r"[0-9A-Z][0-9A-Z-]{1,9}\.SI", s):
        return s
    if re.fullmatch(r"[A-Z][A-Z0-9-]{0,9}", s):
        return s
    raise ValueError("Unrecognized ticker")


def cnkey(symbol):
    return symbol.startswith(("sh", "sz", "bj"))


def market_for(symbol):
    if cnkey(symbol):
        return "CN"
    return MARKET_SUFFIXES.get(symbol.partition(".")[2], "US")


def market_currency(symbol):
    return MARKETS[market_for(symbol)][1]


def tencent_code(symbol, realtime=False):
    """`realtime` asks Tencent's live feed for Hong Kong and New York; mainland codes have no `r_` twin."""
    if cnkey(symbol):
        return symbol
    if symbol.endswith(".HK"):
        code = HK_INDEXES[symbol] if symbol in HK_INDEXES else "hk" + symbol.split(".")[0].zfill(5)
    elif symbol in REGIONAL_INDEXES or symbol.endswith(".SI"):
        return None
    elif symbol.endswith(".T"):
        code = "jp" + symbol.split(".")[0]
    elif symbol.endswith((".KS", ".KQ", ".KN")):
        code = "kr" + symbol.split(".")[0]
    else:
        code = "us" + symbol
    return "r_" + code if realtime and code.startswith(("hk", "us")) else code


def exchange_timezone(symbol):
    return MARKET_TIMEZONES[market_for(symbol)]


def field_number(fields, index, *, factor=1, zero=False):
    try:
        value = float(fields[index]) * factor
    except (ValueError, IndexError, OverflowError):
        return None
    return value if math.isfinite(value) and (zero or value != 0) else None


def quote_details(fields, symbol):
    mainland = cnkey(symbol)
    fields_by_name = {"open": 5, "high": 33, "low": 34, "amplitude_pct": 43}
    details = {name: field_number(fields, index) for name, index in fields_by_name.items()}
    details["turnover_amount"] = field_number(fields, 37, factor=10000 if mainland else 1)
    if mainland and len(fields) > 35 and fields[35].count("/") == 2:
        full_amount = field_number(fields[35].split("/"), 2)
        if full_amount is not None:
            details["turnover_amount"] = full_amount
    if symbol in INDEX_SYMBOLS:
        return details
    factors = {"turnover_pct": (38, 1), "pe": (39, 1), "pb": (46 if mainland else 47, 1),
               "market_cap": (45, 100000000), "float_cap": (44, 100000000)}
    if mainland:
        factors.update(relative_volume=(49, 1), limit_up=(47, 1), limit_down=(48, 1))
    details.update({name: field_number(fields, index, factor=factor) for name, (index, factor) in factors.items()})
    for side, start in (("bid", 9), ("ask", 19)):
        levels = []
        for depth in range(5 if mainland else 1):
            price = field_number(fields, start + depth * 2)
            size = field_number(fields, start + depth * 2 + 1, factor=100 if mainland else 1)
            levels.append({"price": price, "size": size} if price and price > 0 else None)
        details[side] = levels
    return details


def parse_tencent(raw, wanted):
    codes = {}
    for symbol in wanted:
        code = tencent_code(symbol)
        if code:
            codes.setdefault(code, []).append(symbol)
        twin = tencent_code(symbol, realtime=True)
        if twin != code:
            codes.setdefault(twin, []).append(symbol)
    out = {}
    # Realtime codes carry an underscore (`r_hk00700`), so the code charset must include it.
    for code, data in re.findall(r'v_([a-zA-Z0-9_-]+)="([^"]*)"', raw):
        candidates = codes.get(code)
        if not candidates:
            continue
        fields = data.split("~")
        try:
            regional = code.startswith(("jp", "kr"))
            symbol = next((item for item in candidates if item == fields[2].upper()), None) if regional else candidates[0]
            if symbol is None:
                continue
            # Stamp formats are per exchange, not per code prefix: the realtime twin is `r_hk…`.
            stamp = datetime.strptime(fields[30], "%Y%m%d%H%M%S" if cnkey(symbol)
                                      else "%Y/%m/%d %H:%M:%S" if market_for(symbol) == "HK"
                                      else "%Y-%m-%d %H:%M:%S")
            stamp = stamp.replace(tzinfo=CN if regional else exchange_timezone(symbol))
            price, previous = float(fields[3]), float(fields[4])
            size = int(float(fields[6])) * (100 if cnkey(symbol) else 1)
            if not all(map(math.isfinite, (price, previous))) or min(price, previous) <= 0 or size < 0:
                continue
            currency = market_currency(symbol)
            quoted_currency = fields[75] if market_for(symbol) == "HK" and len(fields) > 75 else currency
            details = ({name: field_number(fields, index) for name, index in (("open", 5), ("high", 33), ("low", 34))}
                       if regional else quote_details(fields, symbol))
            out[symbol] = {
                "symbol": symbol, "name": fields[1] or symbol,
                "price": price, "previous_close": previous,
                "change_pct": (price / previous - 1) * 100, "volume": size,
                "currency": currency,
                "quote_currency": quoted_currency if quoted_currency in ("CNY", "HKD", "USD") else currency,
                "source": "tencent", "source_url": QUOTE_URL + code,
                "realtime": code.startswith("r_"),
                "as_of": stamp.astimezone(UTC).isoformat(), "received_at": now().isoformat(),
                **details,
            }
        except (ValueError, IndexError, OverflowError):
            continue
    return out


async def fetch_quotes(client, symbols, realtime=False):
    """Batch quote feed.  `realtime` asks Tencent's live feed, which only answers one code per request.

    Measured: a batch that mixes `r_hk00700` with any other code answers with nothing at all, so the
    live path is one solo request per Hong Kong or New York symbol and stays on a slower cadence.
    """
    if realtime:
        out = {}
        for symbol in symbols:
            code = tencent_code(symbol, realtime=True)
            if not code.startswith("r_"):
                continue
            response = await client.get(QUOTE_URL + code)
            response.raise_for_status()
            out.update(parse_tencent(response.content.decode("gb18030", errors="replace"), {symbol}))
        return out
    codes = {code for symbol in symbols if (code := tencent_code(symbol))}
    if not codes:
        return {}
    response = await client.get(QUOTE_URL + ",".join(sorted(codes)))
    response.raise_for_status()
    return parse_tencent(response.content.decode("gb18030", errors="replace"), symbols)


def present(q, at=None):
    at = at or now()
    stamp = datetime.fromisoformat(q["as_of"])
    age = (at - stamp).total_seconds()
    phase = q.get("market_state")
    if cnkey(q["symbol"]):
        local = at.astimezone(CN)
        hm = local.hour * 60 + local.minute
        if local.weekday() >= 5:
            phase = "closed_weekend"
        elif 690 <= hm < 780:
            phase = "lunch"
        elif hm < 570 or hm >= 900:
            phase = "closed_hours"
        elif stamp.astimezone(CN).date() != local.date():
            phase = "closed_or_no_session_quote"
        else:
            phase = "session_window"
    # A realtime tick is honest for a minute: the bus only re-reads it every thirty seconds, while
    # a plain snapshot that is twelve seconds old is genuinely behind the tape.
    horizon = 60 if q.get("realtime") else 12
    return dict(q, stale=age > horizon or age < -10 or (q.get("feed_delay_seconds") or 0) > 0,
                market_state=phase or "unknown", age_seconds=round(age, 2))



def volume_lot_shares(symbol):
    """Multiplier from Tencent wire volume field to shares: STAR Market quotes in shares, other A-shares in 100-share lots."""
    s = str(symbol or "").strip().lower().replace(".", "")
    digits = s[2:] if s[:2] in ("sh", "sz", "bj") else s
    if digits.startswith(("688", "689")):
        return 1
    return 100 if cnkey(symbol) else 1
