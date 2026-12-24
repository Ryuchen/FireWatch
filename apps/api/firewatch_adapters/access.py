"""Request-scoped accessor for the shared MarketDataFacade singleton on app.state."""


def get_facade(request):
    state = request.app.state
    facade = getattr(state, "market_facade", None)
    if facade is None:
        from firewatch_adapters.registry import build_default_facade
        store = getattr(getattr(state, "catalog_sync", None), "store", None)
        facade = build_default_facade(catalog_store=store)
        state.market_facade = facade
    return facade
