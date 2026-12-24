"""Default adapter registry assembling all market data adapters into a MarketDataFacade."""

from firewatch_adapters.binance import BinanceAdapter
from firewatch_adapters.coingecko import CoinGeckoAdapter
from firewatch_adapters.eastmoney import EastmoneyAdapter
from firewatch_adapters.facade import MarketDataFacade
from firewatch_adapters.local_compute import LocalComputeAdapter
from firewatch_adapters.runtime import ProviderRuntime
from firewatch_adapters.sina import SinaAdapter
from firewatch_adapters.sina_futures import SinaFuturesAdapter
from firewatch_adapters.tencent import TencentAdapter
from firewatch_adapters.yahoo import YahooAdapter


def build_default_facade(catalog_store=None) -> MarketDataFacade:
    adapters = {}
    for cls in (
        TencentAdapter, EastmoneyAdapter, SinaAdapter, YahooAdapter,
        SinaFuturesAdapter, BinanceAdapter, CoinGeckoAdapter, LocalComputeAdapter,
    ):
        instance = cls()
        adapters[instance.id] = instance
    return MarketDataFacade(adapters=adapters, runtime=ProviderRuntime(), catalog_store=catalog_store)
