"""Small transparent research universes; never mistaken for market-wide scanning."""
import re
from firewatch_sources import normalize

NAMES = {
    "崇达": "sz002815", "崇达技术": "sz002815",
    "大港股份": "sz002077", "常山北明": "sz000158",
    "沪电股份": "sz002463", "胜宏科技": "sz300476", "深南电路": "sz002916",
    "生益电子": "sh688183", "景旺电子": "sh603228", "奥士康": "sz002913",
    "长电科技": "sh600584", "通富微电": "sz002156", "华天科技": "sz002185",
    "太极实业": "sh600667", "伟测科技": "sh688372", "四川长虹": "sh600839",
    "莲花控股": "sh600186", "国风新材": "sz000859", "金证股份": "sh600446",
    "香江控股": "sh600162", "大位科技": "sh600589", "万通发展": "sh600246",
    "云鼎科技": "sz000409", "神州数码": "sz000034", "航发科技": "sh600391",
    "航天发展": "sz000547", "日出东方": "sh603366", "圣龙股份": "sh603178",
    "金螳螂": "sz002081", "华建集团": "sh600629", "华阳国际": "sz002949",
    "欧派家居": "sh603833", "顾家家居": "sh603816", "兔宝宝": "sz002043",
    "腾讯控股": "0700.HK", "苹果公司": "AAPL", "英伟达": "NVDA",
}
ENGLISH_NAMES = {
    "Suntak": "sz002815", "WUS Printed Circuit": "sz002463",
    "Victory Giant": "sz300476", "Shennan Circuits": "sz002916",
    "Shengyi Electronics": "sh688183", "Kinwong": "sh603228",
    "Tongfu Microelectronics": "sz002156", "JCET": "sh600584",
    "Huatian Technology": "sz002185", "Sichuan Changhong": "sh600839",
}
BASKETS = {
    "PCB": ["sz002815", "sz002463", "sz300476", "sz002916", "sh688183", "sh603228"],
    "封测": ["sh600584", "sz002156", "sz002185", "sh600667", "sh688372", "sz002077"],
    "家装": ["sz002081", "sh600629", "sz002949", "sh603833", "sh603816", "sz002043"],
    "昇腾": ["sz000158", "sh600839", "sz000034", "sz000409", "sh600186", "sz002815"],
}

def sector_catalog():
    names = {symbol: name for name, symbol in NAMES.items()}
    english = {symbol: name for name, symbol in ENGLISH_NAMES.items()}
    return {sector: [{"symbol": symbol, "name": names[symbol],
                      "name_en": english.get(symbol)} for symbol in symbols]
            for sector, symbols in BASKETS.items()}


def scope(message, selected, symbol_cn, locale="en", preferred_sector=None, follow_up=False, limit=6,
          *, watch_sector=None, mind_pool=False):
    # Names are explicit just like codes; a curated sector basket is an opt-in approximate universe.
    hits = [(m.start(), m.group(0)) for m in re.finditer(
        r"(?i)(?<![a-z0-9.])(?:[a-z0-9-]{2,10}\.(?:hk|t|ks|kq|kn|si|jp|kr|sg)|(?:sz|sh|bj)?\d{6}(?:\.(?:sz|ss|sh|bj))?)(?![a-z0-9.])",
        message)]
    hits += [(message.find(k),v) for k,v in NAMES.items() if k in message]
    named_ranges = []
    for name, symbol in ENGLISH_NAMES.items():
        match = re.search(r"(?<![A-Za-z0-9])"+re.escape(name)+r"(?![A-Za-z0-9])",message,re.I)
        if match:
            hits.append((match.start(),symbol))
            named_ranges.append(match.span())
    upper = message.upper()
    sectors = {"PCB":("PCB",), "封测":("封测","PACKAGING","TESTING"), "家装":("家装","HOME IMPROVEMENT"), "昇腾":("昇腾","ASCEND")}
    english = {"PCB":"PCB", "封测":"Semiconductor packaging and testing","家装":"Home improvement","昇腾":"Ascend"}
    sector = next((name for name, aliases in sectors.items() if any(x in upper for x in aliases)), None)
    us_exclusions = {"AI", "PCB", "ETF", "MA", "K", "PE", "PB", "RSI", "MACD", "OHLC",
                     "TTM", "CFO", "CAPEX", "FCF", "GAAP", "ROE", "ROIC",
                     "USD", "CNY", "HKD", "JPY", "KRW", "SGD", "NASDAQ", "NYSE", "A", "B", "T"}
    for match in re.finditer(r"(?<![A-Za-z0-9.])(\$)?([A-Z][A-Z0-9-]{0,9})(?![A-Za-z0-9.-])", message):
        inside_name = any(start <= match.start() < end for start, end in named_ranges)
        is_indicator = re.fullmatch(r"(?:MA|EMA|SMA)\d+", match[2]) is not None
        if match[1] or (not inside_name and not is_indicator and match[2] not in us_exclusions and not sector):
            hits.append((match.start(), match[2]))
    if hits:
        initial = [v for _,v in sorted(hits)]
        tag = "指定标的" if locale=="zh" else "explicit symbols"
    elif preferred_sector or (sector and re.search(r"筛选|比较|对比|龙头|板块|观察|screen|compare|sector|watch|leader",message,re.I)):
        sector = sector or preferred_sector
        initial = BASKETS[sector]
        tag = sector + "样本（非全市场）" if locale=="zh" else english[sector] + " sample (not market-wide)"
    else:
        initial = selected
        if mind_pool:
            tag = "脑图标的（非全市场）" if locale == "zh" else "research map symbols (not market-wide)"
        elif follow_up:
            tag = "会话标的" if locale == "zh" else "previous research scope"
        elif watch_sector is not None:
            tag = f"自选池 · {watch_sector or '未分类'}（非全市场）" if locale == "zh" else (
                f"watchlist · {english.get(watch_sector, watch_sector) if watch_sector else 'uncategorized'} (not market-wide)")
        else:
            tag = "自选池（非全市场）" if locale == "zh" else "watchlist (not market-wide)"
    symbols = []
    seen = set()
    for raw in initial:
        if not isinstance(raw,str):
            continue
        try:
            key = symbol_cn(raw) or normalize(raw)
        except ValueError:
            continue
        if key not in seen:
            symbols.append(key)
            seen.add(key)
            if len(symbols) == limit:
                break
    return symbols, tag

def shortlist(evidence):
    """Only compare the latest common session; no estimate when evidence is missing."""
    days = {ev.get("daily_date") for ev in evidence if ev.get("daily_date")}
    if not days:
        return []
    latest_day = max(days)
    ranks=[]
    for ev in evidence:
        if ev.get("daily_date") != latest_day:
            continue
        b=(ev.get("breakout") or {}).get("latest") or {}
        mm=(ev.get("intraday") or {}).get("intervals",{})
        if not b or b.get("relative_volume") is None:
            continue
        count=sum(v.get("strict_multihead") is True
                  and str((v.get("last_bar") or {}).get("time","")).startswith(latest_day)
                  for v in mm.values())
        excess=(ev.get("excess_return_vs_399107") or {}).get("5")
        ranks.append((bool(b.get("volume_confirmed")),bool(b.get("close_breakout")),count,excess,float(b["relative_volume"]),ev["symbol"]))
    return sorted(ranks,key=lambda x:(x[0],x[1],x[2], x[3] if x[3] is not None else float("-inf"),x[4]),reverse=True)


def sector_screen(evidence):
    ranks = shortlist(evidence)
    daily_dates = {ev["symbol"]: ev.get("daily_date") for ev in evidence}
    return {
        "date": daily_dates[ranks[0][-1]] if ranks else None,
        "rows": [
            {"symbol": symbol, "volume_confirmed": confirmed,
             "close_breakout": breakout, "strict_intervals": intervals,
             "relative_volume": volume}
            for confirmed, breakout, intervals, _, volume, symbol in ranks
        ],
    }
