"""Feed quality: Tencent's live HK/New York feed plus a cross-source sanity check.

Two problems the fallback chain cannot solve on its own:

* Tencent's plain Hong Kong and New York codes answer with the last snapshot, not the live tick.
  The `r_` twin answers with the current tick, but it only works when it is the *only* code in a
  request, so it has to be fetched one symbol at a time.
* A channel can be alive yet stale, which looks exactly like a fresh quote. The bus re-reads the
  next provider in the chain for a rotating sample and records how far the two prices disagree.
"""

import asyncio

import httpx

from firewatch_data import QUOTE_CHANNELS, chain_for, feed_delay
from firewatch_sources import exchange_timezone, fetch_quotes, market_for, normalize, now

TOLERANCE = 0.005   # 0.5%: past this the channels disagree and one of them is stale
SESSION_WINDOWS = {"HK": (9 * 60 + 30, 16 * 60 + 10), "US": (9 * 60 + 30, 16 * 60)}


def session_open(symbol, market, at):
    """Markets without a realtime twin are never worth a live request."""
    if market not in SESSION_WINDOWS:
        return False
    local = at.astimezone(exchange_timezone(symbol))
    start, finish = SESSION_WINDOWS[market]
    return start <= local.hour * 60 + local.minute < finish


def prefer(prior, quote):
    """Which of two rows for the same symbol to keep.

    The newest exchange stamp wins. When two channels answer with the same stamp, the one that
    declares the smaller lag keeps — that is what stops Yahoo's fifteen-second row from replacing
    Tencent's tick, and what lets a genuinely newer secondary row through instead of hard-coding
    "never overwrite Tencent". With equal stamps and equal declared lag, the streaming `r_` twin wins.
    """
    if quote["as_of"] != prior["as_of"]:
        return quote["as_of"] > prior["as_of"]
    lag = feed_delay(quote["source"], market_for(quote["symbol"]))
    prior_lag = feed_delay(prior["source"], market_for(prior["symbol"]))
    if lag != prior_lag:
        return lag < prior_lag
    return bool(quote.get("realtime")) and not bool(prior.get("realtime"))


class FeedBus:
    def __init__(self, store, client, market, cadence=30, sample=4):
        self.store = store
        self.client = client
        self.market = market
        self.cadence = cadence
        self.sample = sample
        self.state = {}
        self.cursor = 0
        self.rounds = 0
        self.live = {}   # symbol -> stamp of the last `r_` tick the bus took

    async def run(self):
        while True:
            symbols = sorted(self.market.symbols())
            self.rounds += 1
            if symbols:
                for symbol in self.next_sample(symbols):
                    await self.upgrade(symbol)
                    await self.check(symbol)
            await asyncio.sleep(self.cadence if symbols else 30)

    def next_sample(self, symbols):
        """Rotate through the watch list instead of always probing the same three symbols."""
        start = self.cursor % len(symbols)
        self.cursor += self.sample
        picks = {(start + offset) % len(symbols) for offset in range(min(self.sample, len(symbols)))}
        return [symbols[index] for index in sorted(picks)]

    async def upgrade(self, symbol, at=None):
        """Pull the live `r_` tick for an open Hong Kong or New York session."""
        market = market_for(symbol)
        if market not in SESSION_WINDOWS or not session_open(symbol, market, at or now()):
            return
        try:
            live = (await fetch_quotes(self.client, {symbol}, realtime=True)).get(symbol)
        except (httpx.HTTPError, ValueError, KeyError, IndexError, TypeError) as exc:
            self.market.errors["tencent-realtime"] = type(exc).__name__
            return
        if live is None:
            # `r_` codes answer with `v_pv_none_match` when there is no realtime twin; that is a
            # feed shape, not a failure, so it is recorded but never counted as an outage.
            self.live[symbol] = None
            return
        self.market.remember(symbol, live)
        self.live[symbol] = live["as_of"]
        self.market.errors.pop("tencent-realtime", None)

    async def check(self, symbol):
        """Compare the stored snapshot with the next channel that can answer for this market."""
        primary = self.market.quotes.get(normalize(symbol))
        if not primary:
            return
        market = market_for(symbol)
        for provider in chain_for("quote", market):
            if provider == primary["source"]:
                continue
            fetcher = QUOTE_CHANNELS.get(provider)
            if fetcher is None:
                continue
            try:
                alternate = (await fetcher(self.client, {symbol})).get(symbol)
            except Exception:   # a channel failure is a feed condition, not a crash of the tick loop
                self._record(symbol, primary["source"], provider, None, "unavailable")
                return
            if alternate is None:
                continue
            diff = abs(alternate["price"] / primary["price"] - 1.0) if primary["price"] else None
            state = "agree" if diff is not None and diff <= TOLERANCE else "diverge"
            self._record(symbol, primary["source"], provider, diff, state)
            if self.store is not None:
                self.store.record_agreement(symbol, primary["source"], provider,
                                            None if diff is None else round(diff * 100, 3), state)
                self.store.health(provider, state == "agree",
                                  None if state == "agree" else f"price differs by {diff:.2%}")
            return
        self._record(symbol, primary["source"], None, None, "single_channel")

    def _record(self, symbol, primary, secondary, diff, state):
        self.state[symbol] = {"primary": primary, "secondary": secondary,
                              "diff_pct": None if diff is None else round(diff * 100, 3),
                              "state": state,
                              "delay_seconds": feed_delay(secondary or primary, market_for(symbol))}

    def summary(self):
        diverged = sorted(symbol for symbol, item in self.state.items() if item["state"] == "diverge")
        return {"checked": len(self.state), "diverged": diverged,
                "live": {symbol: stamp for symbol, stamp in sorted(self.live.items())},
                "detail": {symbol: self.state[symbol] for symbol in sorted(self.state)}}
