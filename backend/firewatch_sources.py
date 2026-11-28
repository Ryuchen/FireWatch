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
DAILY_URL = "https://ifzq.gtimg.cn/appstock/app/fqkline/get"
MINUTE_URL = "https://ifzq.gtimg.cn/appstock/app/kline/mkline"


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
    if s in {"SH000001", "SH000300", "SH000688", "SZ399001", "SZ399006", "SZ399107"}:
        return s.lower()
    match = re.fullmatch(r"(?:(SH|SZ|BJ))?([036489]\d{5})(?:\.(SH|SZ|SS|BJ))?", s)
    if match:
        prefix, code, suffix = match.groups()
        if code[0] in "69" and not code.startswith("92"):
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
    if re.fullmatch(r"[A-Z][A-Z0-9-]{0,9}", s):
        return s
    raise ValueError("Unrecognized ticker")


def cnkey(symbol):
    return symbol.startswith(("sh", "sz", "bj"))


def tencent_code(symbol):
    if cnkey(symbol):
        return symbol
    if symbol.endswith(".HK"):
        return "hk" + symbol.split(".")[0].zfill(5)
    return "us" + symbol


def exchange_timezone(symbol):
    return CN if cnkey(symbol) else HK if symbol.endswith(".HK") else NY


def parse_tencent(raw, wanted):
    codes = {tencent_code(symbol): symbol for symbol in wanted}
    out = {}
    for code, data in re.findall(r'v_([a-zA-Z0-9-]+)="([^"]*)"', raw):
        symbol = codes.get(code)
        if symbol is None:
            continue
        fields = data.split("~")
        try:
            stamp = datetime.strptime(fields[30], "%Y%m%d%H%M%S" if cnkey(symbol)
                                      else "%Y/%m/%d %H:%M:%S" if code.startswith("hk")
                                      else "%Y-%m-%d %H:%M:%S")
            stamp = stamp.replace(tzinfo=exchange_timezone(symbol))
            price, previous = float(fields[3]), float(fields[4])
            size = int(float(fields[6])) * (100 if cnkey(symbol) else 1)
            if not all(map(math.isfinite, (price, previous))) or min(price, previous) <= 0 or size < 0:
                continue
            out[symbol] = {
                "symbol": symbol, "name": fields[1] or symbol,
                "price": price, "previous_close": previous,
                "change_pct": (price / previous - 1) * 100, "volume": size,
                "currency": "CNY" if cnkey(symbol) else "HKD" if code.startswith("hk") else "USD",
                "source": "tencent", "source_url": QUOTE_URL + code,
                "as_of": stamp.astimezone(UTC).isoformat(), "received_at": now().isoformat(),
            }
        except (ValueError, IndexError, OverflowError):
            continue
    return out


async def fetch_quotes(client, symbols):
    if not symbols:
        return {}
    response = await client.get(QUOTE_URL + ",".join(sorted(map(tencent_code, symbols))))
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
    return dict(q, stale=age > 12 or age < -10 or (q.get("feed_delay_seconds") or 0) > 0,
                market_state=phase or "unknown", age_seconds=round(age, 2))
