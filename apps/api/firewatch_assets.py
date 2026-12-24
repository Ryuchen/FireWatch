"""Canonical multi-asset instrument model and symbol-to-AssetRef resolution.

Stock and A-share ETF symbols keep their existing canonical forms (``sh600519``, ``sh510300``).
Explicit namespaces avoid colliding with stock tickers: ``FUT:IF0`` / ``FUT:AU2702`` for domestic
futures (main-continuous code ends in 0, specific contracts carry 3-4 month digits), ``FUT:HF_GC``
for international futures, ``CRYPTO:BTC`` for crypto base assets and ``CMDTY:GOLD`` for commodity
benchmarks. Source-specific tickers (``nf_IF0``, ``GC=F``, ``BTCUSDT``, ``au2702``) live in ``meta``
or adapter mappings and never replace the canonical symbol.
"""

from dataclasses import dataclass, field
import re
from typing import Any

from firewatch_sources import INDEX_SYMBOLS, market_currency, market_for, normalize


class AssetClass:
    EQUITY = "equity"
    INDEX = "index"
    ETF = "etf"
    FUTURES = "futures"
    CRYPTO = "crypto"
    COMMODITY = "commodity"
    ALL = frozenset({EQUITY, INDEX, ETF, FUTURES, CRYPTO, COMMODITY})


@dataclass
class AssetRef:
    symbol: str
    asset_class: str
    market: str
    currency: str
    instrument: str
    name: str = ""
    unit_label: str = ""
    meta: dict[str, Any] = field(default_factory=dict, compare=False)


# Domestic futures product metadata: exchange code used by Eastmoney clist fs filters, price unit
# label and exchange contract multiplier (multiplier only estimates turnover when source omits it).
CN_FUTURES_PRODUCTS: dict[str, dict[str, Any]] = {
    "IF": {"name": "沪深300股指", "exchange": "中金所", "exchange_short": "CFFEX", "unit": "点", "multiplier": 300},
    "IC": {"name": "中证500股指", "exchange": "中金所", "exchange_short": "CFFEX", "unit": "点", "multiplier": 200},
    "IM": {"name": "中证1000股指", "exchange": "中金所", "exchange_short": "CFFEX", "unit": "点", "multiplier": 200},
    "IH": {"name": "上证50股指", "exchange": "中金所", "exchange_short": "CFFEX", "unit": "点", "multiplier": 300},
    "T": {"name": "10年期国债", "exchange": "中金所", "exchange_short": "CFFEX", "unit": "点", "multiplier": 10000},
    "TF": {"name": "5年期国债", "exchange": "中金所", "exchange_short": "CFFEX", "unit": "点", "multiplier": 10000},
    "TS": {"name": "2年期国债", "exchange": "中金所", "exchange_short": "CFFEX", "unit": "点", "multiplier": 20000},
    "TL": {"name": "30年期国债", "exchange": "中金所", "exchange_short": "CFFEX", "unit": "点", "multiplier": 10000},
    "AU": {"name": "沪金", "exchange": "上期所", "exchange_short": "SHFE", "unit": "元/克", "multiplier": 1000},
    "AG": {"name": "沪银", "exchange": "上期所", "exchange_short": "SHFE", "unit": "元/千克", "multiplier": 15},
    "CU": {"name": "沪铜", "exchange": "上期所", "exchange_short": "SHFE", "unit": "元/吨", "multiplier": 5},
    "AL": {"name": "沪铝", "exchange": "上期所", "exchange_short": "SHFE", "unit": "元/吨", "multiplier": 5},
    "ZN": {"name": "沪锌", "exchange": "上期所", "exchange_short": "SHFE", "unit": "元/吨", "multiplier": 5},
    "PB": {"name": "沪铅", "exchange": "上期所", "exchange_short": "SHFE", "unit": "元/吨", "multiplier": 5},
    "NI": {"name": "沪镍", "exchange": "上期所", "exchange_short": "SHFE", "unit": "元/吨", "multiplier": 1},
    "SN": {"name": "沪锡", "exchange": "上期所", "exchange_short": "SHFE", "unit": "元/吨", "multiplier": 1},
    "RB": {"name": "螺纹钢", "exchange": "上期所", "exchange_short": "SHFE", "unit": "元/吨", "multiplier": 10},
    "HC": {"name": "热轧卷板", "exchange": "上期所", "exchange_short": "SHFE", "unit": "元/吨", "multiplier": 10},
    "RU": {"name": "天然橡胶", "exchange": "上期所", "exchange_short": "SHFE", "unit": "元/吨", "multiplier": 10},
    "FU": {"name": "燃料油", "exchange": "上期所", "exchange_short": "SHFE", "unit": "元/吨", "multiplier": 10},
    "BU": {"name": "石油沥青", "exchange": "上期所", "exchange_short": "SHFE", "unit": "元/吨", "multiplier": 10},
    "SC": {"name": "上海原油", "exchange": "上能源", "exchange_short": "INE", "unit": "元/桶", "multiplier": 1000},
    "LU": {"name": "低硫燃料油", "exchange": "上能源", "exchange_short": "INE", "unit": "元/吨", "multiplier": 10},
    "NR": {"name": "20号胶", "exchange": "上能源", "exchange_short": "INE", "unit": "元/吨", "multiplier": 10},
    "M": {"name": "豆粕", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 10},
    "Y": {"name": "豆油", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 10},
    "P": {"name": "棕榈油", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 10},
    "A": {"name": "豆一", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 10},
    "C": {"name": "玉米", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 10},
    "CS": {"name": "玉米淀粉", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 10},
    "I": {"name": "铁矿石", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 100},
    "J": {"name": "焦炭", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 100},
    "JM": {"name": "焦煤", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 60},
    "JD": {"name": "鸡蛋", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/500千克", "multiplier": 10},
    "LH": {"name": "生猪", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 16},
    "PP": {"name": "聚丙烯", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 5},
    "L": {"name": "聚乙烯", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 5},
    "V": {"name": "聚氯乙烯", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 5},
    "EG": {"name": "乙二醇", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 10},
    "EB": {"name": "苯乙烯", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 5},
    "PG": {"name": "液化石油气", "exchange": "大商所", "exchange_short": "DCE", "unit": "元/吨", "multiplier": 20},
    "CF": {"name": "棉花", "exchange": "郑商所", "exchange_short": "CZCE", "unit": "元/吨", "multiplier": 5},
    "SR": {"name": "白糖", "exchange": "郑商所", "exchange_short": "CZCE", "unit": "元/吨", "multiplier": 10},
    "TA": {"name": "PTA", "exchange": "郑商所", "exchange_short": "CZCE", "unit": "元/吨", "multiplier": 5},
    "MA": {"name": "甲醇", "exchange": "郑商所", "exchange_short": "CZCE", "unit": "元/吨", "multiplier": 10},
    "OI": {"name": "菜籽油", "exchange": "郑商所", "exchange_short": "CZCE", "unit": "元/吨", "multiplier": 10},
    "RM": {"name": "菜粕", "exchange": "郑商所", "exchange_short": "CZCE", "unit": "元/吨", "multiplier": 10},
    "FG": {"name": "玻璃", "exchange": "郑商所", "exchange_short": "CZCE", "unit": "元/吨", "multiplier": 20},
    "SA": {"name": "纯碱", "exchange": "郑商所", "exchange_short": "CZCE", "unit": "元/吨", "multiplier": 20},
    "UR": {"name": "尿素", "exchange": "郑商所", "exchange_short": "CZCE", "unit": "元/吨", "multiplier": 20},
    "AP": {"name": "苹果", "exchange": "郑商所", "exchange_short": "CZCE", "unit": "元/吨", "multiplier": 10},
    "LC": {"name": "碳酸锂", "exchange": "广期所", "exchange_short": "GFEX", "unit": "元/吨", "multiplier": 1},
    "SI": {"name": "工业硅", "exchange": "广期所", "exchange_short": "GFEX", "unit": "元/吨", "multiplier": 5},
}

CN_MAIN_FUTURES = (
    "IF0", "IC0", "IM0", "IH0", "T0", "AU0", "AG0", "CU0", "AL0", "RB0", "I0", "SC0",
    "FU0", "RU0", "TA0", "MA0", "PP0", "FG0", "SA0", "M0", "Y0", "P0", "C0", "SR0",
    "CF0", "OI0", "RM0", "JD0", "LH0", "LC0", "SI0", "ZN0", "NI0",
)

# International futures canonical keys use HF_ prefix so they never clash with domestic product codes.
INTL_FUTURES_CATALOG = [
    {"key": "HF_GC", "name": "COMEX黄金", "sina": "hf_GC", "tencent": "hf_GC", "yahoo": "GC=F", "unit": "美元/盎司"},
    {"key": "HF_SI", "name": "COMEX白银", "sina": "hf_SI", "tencent": "hf_SI", "yahoo": "SI=F", "unit": "美元/盎司"},
    {"key": "HF_CL", "name": "NYMEX原油", "sina": "hf_CL", "tencent": "hf_CL", "yahoo": "CL=F", "unit": "美元/桶"},
    {"key": "HF_OIL", "name": "布伦特原油", "sina": "hf_OIL", "tencent": "hf_OIL", "yahoo": "BZ=F", "unit": "美元/桶"},
    {"key": "HF_HG", "name": "COMEX铜", "sina": "hf_HG", "tencent": "hf_HG", "yahoo": "HG=F", "unit": "美分/磅"},
    {"key": "HF_NG", "name": "美国天然气", "sina": "hf_NG", "tencent": "hf_NG", "yahoo": "NG=F", "unit": "美元/百万英热"},
    {"key": "HF_PL", "name": "纽约铂金", "sina": "hf_XPT", "tencent": None, "yahoo": "PL=F", "unit": "美元/盎司"},
    {"key": "HF_XPD", "name": "纽约钯金", "sina": "hf_XPD", "tencent": None, "yahoo": None, "unit": "美元/盎司"},
    {"key": "HF_CAD", "name": "LME伦铜", "sina": "hf_CAD", "tencent": None, "yahoo": None, "unit": "美元/吨"},
    {"key": "HF_AHD", "name": "LME伦铝", "sina": "hf_AHD", "tencent": None, "yahoo": None, "unit": "美元/吨"},
    {"key": "HF_ZSD", "name": "LME伦锌", "sina": "hf_ZSD", "tencent": None, "yahoo": None, "unit": "美元/吨"},
    {"key": "HF_PBD", "name": "LME伦铅", "sina": "hf_PBD", "tencent": None, "yahoo": None, "unit": "美元/吨"},
    {"key": "HF_SND", "name": "LME伦锡", "sina": "hf_SND", "tencent": None, "yahoo": None, "unit": "美元/吨"},
    {"key": "HF_NID", "name": "LME伦镍", "sina": "hf_NID", "tencent": None, "yahoo": None, "unit": "美元/吨"},
    {"key": "HF_S", "name": "CBOT大豆", "sina": "hf_S", "tencent": None, "yahoo": "ZS=F", "unit": "美分/蒲式耳"},
    {"key": "HF_C", "name": "CBOT玉米", "sina": "hf_C", "tencent": None, "yahoo": "ZC=F", "unit": "美分/蒲式耳"},
    {"key": "HF_W", "name": "CBOT小麦", "sina": "hf_W", "tencent": None, "yahoo": "ZW=F", "unit": "美分/蒲式耳"},
    {"key": "HF_SM", "name": "CBOT豆粕", "sina": "hf_SM", "tencent": None, "yahoo": None, "unit": "美元/短吨"},
    {"key": "HF_BO", "name": "CBOT豆油", "sina": "hf_BO", "tencent": None, "yahoo": None, "unit": "美分/磅"},
    {"key": "HF_CT", "name": "美国棉花", "sina": "hf_CT", "tencent": None, "yahoo": None, "unit": "美分/磅"},
    {"key": "HF_KC", "name": "美国咖啡", "sina": "hf_KC", "tencent": None, "yahoo": None, "unit": "美分/磅"},
    {"key": "HF_LE", "name": "美国活牛", "sina": "hf_LE", "tencent": None, "yahoo": None, "unit": "美分/磅"},
]
INTL_FUTURES_BY_KEY = {item["key"]: item for item in INTL_FUTURES_CATALOG}

CRYPTO_CATALOG = [
    {"base": "BTC", "name": "比特币", "coingecko": "bitcoin"},
    {"base": "ETH", "name": "以太坊", "coingecko": "ethereum"},
    {"base": "SOL", "name": "Solana", "coingecko": "solana"},
    {"base": "BNB", "name": "BNB", "coingecko": "binancecoin"},
    {"base": "XRP", "name": "瑞波币", "coingecko": "ripple"},
    {"base": "DOGE", "name": "狗狗币", "coingecko": "dogecoin"},
    {"base": "ADA", "name": "艾达币", "coingecko": "cardano"},
    {"base": "AVAX", "name": "Avalanche", "coingecko": "avalanche-2"},
    {"base": "LINK", "name": "Chainlink", "coingecko": "chainlink"},
    {"base": "TRX", "name": "波场", "coingecko": "tron"},
    {"base": "LTC", "name": "莱特币", "coingecko": "litecoin"},
    {"base": "BCH", "name": "比特币现金", "coingecko": "bitcoin-cash"},
    {"base": "DOT", "name": "Polkadot", "coingecko": "polkadot"},
    {"base": "NEAR", "name": "NEAR", "coingecko": "near"},
    {"base": "SUI", "name": "Sui", "coingecko": "sui"},
    {"base": "UNI", "name": "Uniswap", "coingecko": "uniswap"},
    {"base": "ATOM", "name": "Cosmos", "coingecko": "cosmos"},
    {"base": "ETC", "name": "以太经典", "coingecko": "ethereum-classic"},
    {"base": "APT", "name": "Aptos", "coingecko": "aptos"},
    {"base": "XLM", "name": "恒星币", "coingecko": "stellar"},
    {"base": "HBAR", "name": "Hedera", "coingecko": "hedera-hashgraph"},
    {"base": "FIL", "name": "Filecoin", "coingecko": "filecoin"},
    {"base": "ICP", "name": "Internet Computer", "coingecko": "internet-computer"},
    {"base": "ALGO", "name": "Algorand", "coingecko": "algorand"},
    {"base": "ARB", "name": "Arbitrum", "coingecko": "arbitrum"},
    {"base": "OP", "name": "Optimism", "coingecko": "optimism"},
    {"base": "INJ", "name": "Injective", "coingecko": "injective-protocol"},
    {"base": "TIA", "name": "Celestia", "coingecko": "celestia"},
    {"base": "SEI", "name": "Sei", "coingecko": "sei-network"},
    {"base": "RENDER", "name": "Render", "coingecko": "render-token"},
    {"base": "AAVE", "name": "Aave", "coingecko": "aave"},
    {"base": "PEPE", "name": "Pepe", "coingecko": "pepe"},
    {"base": "SHIB", "name": "柴犬币", "coingecko": "shiba-inu"},
    {"base": "ONDO", "name": "Ondo", "coingecko": "ondo-finance"},
    {"base": "TAO", "name": "Bittensor", "coingecko": "bittensor"},
    {"base": "FET", "name": "Artificial Superintelligence", "coingecko": "artificial-superintelligence-alliance"},
    {"base": "WIF", "name": "dogwifhat", "coingecko": "dogwifcoin"},
    {"base": "BONK", "name": "Bonk", "coingecko": "bonk"},
    {"base": "PYTH", "name": "Pyth Network", "coingecko": "pyth-network"},
]
CRYPTO_BY_BASE = {item["base"]: item for item in CRYPTO_CATALOG}

# Commodity benchmarks with explicit linkage to domestic futures and related ETFs. etf_kind distinguishes
# direct commodity-linked funds from sector-theme funds so UI never mislabels tracking semantics.
COMMODITY_CATALOG = [
    {"key": "GOLD", "name": "黄金", "yahoo": "GC=F", "sina_hf": "hf_GC", "tencent_hf": "hf_GC", "unit": "美元/盎司",
     "cn_futures": "FUT:AU0", "cn_name": "沪金主力", "etf": "sh518880", "etf_name": "黄金ETF", "etf_kind": "commodity_linked"},
    {"key": "SILVER", "name": "白银", "yahoo": "SI=F", "sina_hf": "hf_SI", "tencent_hf": "hf_SI", "unit": "美元/盎司",
     "cn_futures": "FUT:AG0", "cn_name": "沪银主力", "etf": "sz161226", "etf_name": "白银期货LOF", "etf_kind": "commodity_linked"},
    {"key": "WTI", "name": "WTI原油", "yahoo": "CL=F", "sina_hf": "hf_CL", "tencent_hf": "hf_CL", "unit": "美元/桶",
     "cn_futures": "FUT:SC0", "cn_name": "INE原油主力（对应联动，非WTI同合约）",
     "etf": "sz162411", "etf_name": "华宝油气LOF", "etf_kind": "sector_theme"},
    {"key": "BRENT", "name": "布伦特原油", "yahoo": "BZ=F", "sina_hf": "hf_OIL", "tencent_hf": "hf_OIL", "unit": "美元/桶",
     "cn_futures": "FUT:SC0", "cn_name": "INE原油主力（国内对应）",
     "etf": "sz162411", "etf_name": "华宝油气LOF", "etf_kind": "sector_theme"},
    {"key": "COPPER", "name": "铜", "yahoo": "HG=F", "sina_hf": "hf_HG", "tencent_hf": "hf_HG", "unit": "美分/磅",
     "cn_futures": "FUT:CU0", "cn_name": "沪铜主力", "etf": "sh512400", "etf_name": "有色金属ETF（相关主题）", "etf_kind": "sector_theme"},
    {"key": "NATGAS", "name": "天然气", "yahoo": "NG=F", "sina_hf": "hf_NG", "tencent_hf": "hf_NG", "unit": "美元/百万英热",
     "cn_futures": None, "cn_name": None, "etf": None, "etf_name": None, "etf_kind": None},
    {"key": "SOYBEAN", "name": "大豆（CBOT黄豆）", "yahoo": "ZS=F", "sina_hf": "hf_S", "tencent_hf": None, "unit": "美分/蒲式耳",
     "cn_futures": "FUT:A0", "cn_name": "豆一主力（国内对应）", "etf": None, "etf_name": None, "etf_kind": None},
    {"key": "CORN", "name": "玉米", "yahoo": "ZC=F", "sina_hf": "hf_C", "tencent_hf": None, "unit": "美分/蒲式耳",
     "cn_futures": "FUT:C0", "cn_name": "玉米主力", "etf": None, "etf_name": None, "etf_kind": None},
    {"key": "WHEAT", "name": "小麦（CBOT）", "yahoo": "ZW=F", "sina_hf": "hf_W", "tencent_hf": None, "unit": "美分/蒲式耳",
     "cn_futures": None, "cn_name": None, "etf": None, "etf_name": None, "etf_kind": None},
    {"key": "PLATINUM", "name": "铂金", "yahoo": "PL=F", "sina_hf": "hf_XPT", "tencent_hf": None, "unit": "美元/盎司",
     "cn_futures": None, "cn_name": None, "etf": None, "etf_name": None, "etf_kind": None},
]
COMMODITY_BY_KEY = {item["key"]: item for item in COMMODITY_CATALOG}

CN_FUT_SYMBOL_RE = re.compile(r"^FUT:([A-Z]{1,4})(\d{1,4})$")
INTL_FUT_SYMBOL_RE = re.compile(r"^FUT:HF_([A-Z]{1,6})$")
CRYPTO_SYMBOL_RE = re.compile(r"^CRYPTO:([A-Z0-9]{2,15})$")
CMDTY_SYMBOL_RE = re.compile(r"^CMDTY:([A-Z]{2,16})$")
A_ETF_SYMBOL_RE = re.compile(r"^(sh5[0-9]{5}|sz1[56][0-9]{4})$")


def domestic_futures_ref(code: str) -> AssetRef:
    """Build a domestic futures AssetRef from code without FUT: prefix (IF0, au2702, or newer products)."""
    raw = code.strip().upper()
    match = re.fullmatch(r"([A-Z]{1,4})(\d{3,4}|0)", raw)
    if not match:
        raise ValueError(f"无效的国内期货代码：{code}")
    product, digits = match.groups()
    info = CN_FUTURES_PRODUCTS.get(product)
    is_main = digits == "0"
    canonical = f"FUT:{product}{digits}"
    ex = (info or {}).get("exchange_short") or ""
    return AssetRef(
        symbol=canonical,
        asset_class=AssetClass.FUTURES,
        market="CN",
        currency="CNY",
        instrument=product + digits,
        name=f"{info['name']}{'主力连续' if is_main else digits}" if info else (f"{product}连续" if is_main else f"{product}{digits}"),
        unit_label=(info or {}).get("unit") or "",
        meta={
            "product": product,
            "digits": digits,
            "is_main": is_main,
            "exchange": (info or {}).get("exchange") or "",
            "exchange_short": ex,
            "multiplier": (info or {}).get("multiplier"),
            "sina": f"nf_{product}{digits}",
            "em_code": (product + digits) if ex in ("CFFEX", "CZCE") or product == "AD" else (product.lower() + digits),
        },
    )


def intl_futures_ref(key: str) -> AssetRef:
    raw = key.strip().upper()
    info = INTL_FUTURES_BY_KEY.get(raw)
    if info is None:
        raise ValueError(f"暂未接入的国际期货品种：{key}")
    return AssetRef(
        symbol=f"FUT:{info['key']}",
        asset_class=AssetClass.FUTURES,
        market="GLOBAL",
        currency="USD",
        instrument=info["yahoo"],
        name=info["name"],
        unit_label=info["unit"],
        meta={"sina": info["sina"], "tencent": info["tencent"], "yahoo": info["yahoo"], "intl": True},
    )


def crypto_ref(base: str) -> AssetRef:
    b = base.strip().upper()
    if not re.fullmatch(r"[A-Z0-9]{2,15}", b):
        raise ValueError(f"无效的加密货币代码：{base}")
    info = CRYPTO_BY_BASE.get(b)
    return AssetRef(
        symbol=f"CRYPTO:{b}",
        asset_class=AssetClass.CRYPTO,
        market="GLOBAL",
        currency="USD",
        instrument=b,
        name=info["name"] if info else b,
        unit_label="USD",
        meta={
            "base": b,
            "binance": f"{b}USDT",
            "yahoo": f"{b}-USD",
            "coingecko": info["coingecko"] if info else None,
        },
    )


def commodity_ref(key: str) -> AssetRef:
    k = key.strip().upper()
    info = COMMODITY_BY_KEY.get(k)
    if info is None:
        raise ValueError(f"未接入的大宗商品基准：{key}")
    return AssetRef(
        symbol=f"CMDTY:{info['key']}",
        asset_class=AssetClass.COMMODITY,
        market="GLOBAL",
        currency="USD",
        instrument=info["yahoo"],
        name=info["name"],
        unit_label=info["unit"],
        meta={
            "yahoo": info["yahoo"],
            "sina_hf": info["sina_hf"],
            "tencent_hf": info["tencent_hf"],
            "catalog": info,
        },
    )


def parse_asset_ref(symbol: str, asset_class: str | None = None) -> AssetRef:
    """Resolve canonical symbol (or bare crypto/product code when asset_class given) to AssetRef."""
    if not isinstance(symbol, str) or not symbol.strip():
        raise ValueError("标的代码不能为空")
    s = symbol.strip().upper()
    if asset_class == AssetClass.COMMODITY and not s.startswith("CMDTY:"):
        return commodity_ref(s)
    if asset_class == AssetClass.CRYPTO and not s.startswith("CRYPTO:"):
        return crypto_ref(s.removeprefix("CRYPTO:"))
    if asset_class == AssetClass.FUTURES and not s.startswith("FUT:"):
        return intl_futures_ref(s) if s.startswith("HF_") else domestic_futures_ref(s)
    if s.startswith("CMDTY:"):
        if not CMDTY_SYMBOL_RE.fullmatch(s):
            raise ValueError(f"无效的大宗商品代码：{symbol}")
        return commodity_ref(s[6:])
    if s.startswith("CRYPTO:"):
        if not CRYPTO_SYMBOL_RE.fullmatch(s):
            raise ValueError(f"无效的加密货币代码：{symbol}")
        return crypto_ref(s[7:])
    if s.startswith("FUT:"):
        if INTL_FUT_SYMBOL_RE.fullmatch(s):
            return intl_futures_ref(s[4:])
        if CN_FUT_SYMBOL_RE.fullmatch(s):
            return domestic_futures_ref(s[4:])
        raise ValueError(f"无效的期货代码：{symbol}")

    norm = normalize(symbol)
    inferred = asset_class
    if inferred is None:
        if norm in INDEX_SYMBOLS:
            inferred = AssetClass.INDEX
        elif A_ETF_SYMBOL_RE.fullmatch(norm):
            inferred = AssetClass.ETF
        else:
            inferred = AssetClass.EQUITY
    if inferred not in (AssetClass.EQUITY, AssetClass.INDEX, AssetClass.ETF):
        raise ValueError(f"标的 {symbol} 的资产类别应为 {inferred}，但代码形式不符合")
    market = market_for(norm)
    return AssetRef(
        symbol=norm,
        asset_class=inferred,
        market=market,
        currency=market_currency(norm),
        instrument=norm,
        unit_label="",
        meta={},
    )


def is_explicit_asset_symbol(value: str) -> bool:
    return isinstance(value, str) and value.strip().upper().startswith(("FUT:", "CRYPTO:", "CMDTY:"))


def normalize_for_watch(symbol: str, asset_class: str | None = None) -> str:
    """Normalize a symbol for watchlist storage, supporting explicit multi-asset namespaces."""
    return parse_asset_ref(symbol, asset_class).symbol
