"""Sina quote adapter: mainland A-share and HK equity/index/ETF quotes via hq.sinajs.cn."""

from firewatch_adapters.ports import MarketDataAdapter
from firewatch_data import SINA_QUOTE, SINA_REFERER, parse_sina, sina_code


class SinaAdapter(MarketDataAdapter):
    id = "sina"
    name = "新浪财经"
    rate_limit = 4.0
    burst = 8
    default_timeout = 8.0
    asset_classes = frozenset({"equity", "index", "etf"})
    capabilities = frozenset({"quotes"})

    async def fetch_quotes(self, ctx, refs):
        wanted = [r.symbol for r in refs if sina_code(r.symbol)]
        if not wanted:
            return {}
        codes = sorted(set(sina_code(symbol) for symbol in wanted))
        text = await ctx.runtime.get_text(
            ctx.client, SINA_QUOTE + ",".join(codes), encoding="gb18030",
            headers={"Referer": SINA_REFERER}, adapter=self, timeout=self.default_timeout,
        )
        quotes = parse_sina(text, wanted)
        by_symbol = {r.symbol: r for r in refs}
        for symbol, quote in quotes.items():
            quote["change_basis"] = "prev_close"
            ref = by_symbol.get(symbol)
            if ref is not None:
                quote["asset_class"] = ref.asset_class
        return quotes
