"""FastAPI wiring: mounts the domain routers, wires stores and environment config, and serves the built workbench."""
from typing import Any

import asyncio
import json
from contextlib import asynccontextmanager
from dataclasses import asdict
from pathlib import Path
from types import SimpleNamespace

import httpx
from fastapi import FastAPI, HTTPException, Request, WebSocket, WebSocketDisconnect
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from firewatch_backtest import router as backtest_router
from firewatch_research_index import ReportIndex, bibliography, citation_rows, without_references, router as reports_router

from firewatch_accounts import Identity, research_preferences, router as identity_router
from firewatch_agent import AgentSettings, router as agent_router
from firewatch_catalog import CatalogStore, CatalogSync, router as catalog_router
from firewatch_chat import Research, register_chat
from firewatch_config import catalog_auto, market_db, model_config, tracking_db, trust_proxy
from firewatch_eod_audit import router as eod_audit_router
from firewatch_http import FIREWATCH_USER_AGENT, LOCAL_ORIGIN, http_client, research_client
from firewatch_ledger import LedgerStore, router as ledger_router
from firewatch_market import MarketResearch, router as market_router
from firewatch_migrations import TRACKING_MIGRATIONS, apply_migrations
from firewatch_models import ModelSettings, router as models_router
from firewatch_evolution import EvolutionEngine, router as evolution_router
from firewatch_plan import parse_plan
from firewatch_paper import PaperStore, router as paper_router
from firewatch_paper_strategy import PaperStrategies, router as paper_strategy_router, run_paper_strategies
from firewatch_portfolio import PortfolioRuns, router as portfolio_router
from firewatch_portfolio_optimization import router as portfolio_optimization_router
from firewatch_quant_integrations import router as quant_integrations_router
from firewatch_robustness import router as robustness_router
from firewatch_regional import REGIONAL_MARKETS
from firewatch_screening import (
    DATASET_MAX_BYTES, SCREENING_ID, dataset_records, screening_report, screening_snapshot, stock_dataset,
)
from firewatch_data import fetch_quotes_chain, stamp_quote_quality
from firewatch_feed import FeedBus, prefer
from firewatch_skill_library import SkillLibrary
from firewatch_skills import BY_ID, catalog as skill_catalog, resolve_skill
from firewatch_sources import INDEX_SYMBOLS, DataSources, cnkey, market_for, normalize, now, present, tencent_code
from firewatch_station import router as station_router, run_station
from firewatch_station_history import StationHistory, TradingCalendar
from firewatch_supervisor import Supervisor
from firewatch_tracking import TrackingStore, TrackingWorker, router as tracking_router
from firewatch_symbol_names import router as symbol_names_router
from firewatch_warehouse import WarehouseStore, WarehouseSync
from firewatch_universe import sector_catalog
from firewatch_workspace_docs import WorkspaceDocsStore, router as workspace_docs_router
from firewatch_observatory import router as observatory_router
from firewatch_asset_routes import router as asset_router
from firewatch_stock_intel import router as stock_intel_router
from firewatch_adapters.registry import build_default_facade

WORKBENCH = Path(__file__).resolve().parents[1] / "web" / "dist"


class Market:
    def __init__(self, client):
        self.client = client
        self.quotes = {}
        self.quote_history = {}
        self.warehouse = None
        self.last_saved = {}
        self.offline = {}
        self.subscriptions = {}
        self.cooldown = 0
        self.errors = {}

    def symbols(self):
        return set().union(*self.subscriptions.values())

    def remember(self, symbol, quote):
        prior = self.quotes.get(symbol)
        if prior and not prefer(prior, quote):
            return
        stamp_quote_quality(quote, symbol)
        self.quotes[symbol] = quote
        self.offline.pop(symbol, None)
        if self.warehouse and cnkey(symbol):
            stamp = quote["as_of"]
            if self.last_saved.get(symbol) != stamp[:16]:
                self.warehouse.save_snapshot(symbol, "quote", quote)
                self.last_saved[symbol] = stamp[:16]
        recent = self.quote_history.setdefault(symbol, {})
        recent[quote["as_of"]] = quote
        if len(recent) > 32:
            recent.pop(next(iter(recent)))

    async def run(self):
        loop = asyncio.get_running_loop()
        while True:
            started = loop.time()
            symbols = {symbol for symbol in self.symbols() if tencent_code(symbol)}
            if symbols and started >= self.cooldown:
                try:
                    data = await fetch_quotes_chain(self.client, symbols, self.errors, at=now())
                    if not data:
                        raise ValueError("Empty quote response from every channel")
                    for symbol, quote in data.items():
                        self.remember(symbol, quote)
                except (httpx.HTTPError, ValueError) as exc:
                    self.errors["tencent"] = type(exc).__name__
                    self.cooldown = loop.time() + 5
            current = self.symbols()
            self.offline = {s: q for s, q in self.offline.items() if s in current}
            self.last_saved = {s: t for s, t in self.last_saved.items() if s in current}
            self.quotes = {symbol: quote for symbol, quote in self.quotes.items() if symbol in current}
            self.quote_history = {symbol: recent for symbol, recent in self.quote_history.items() if symbol in current}
            await asyncio.sleep(max(.02, 1 - (loop.time() - started)))

    async def run_regional(self, research):
        """Yahoo answers a batch every 12 seconds; a fully failed round backs off to a minute."""
        while True:
            candidates = [symbol for symbol in sorted(self.symbols()) if market_for(symbol) in REGIONAL_MARKETS
                          and self.quotes.get(symbol, {}).get("source") != "tencent"]
            delivered = 0
            for start in range(0, len(candidates), 8):
                batch = candidates[start:start + 8]
                snapshots = await asyncio.gather(*(research.regional_snapshot(symbol) for symbol in batch))
                active = self.symbols()
                for symbol, snapshot in zip(batch, snapshots):
                    if symbol in active and snapshot:
                        self.remember(symbol, snapshot)
                        delivered += 1
            if candidates and delivered == 0:
                self.errors["yahoo"] = "Regional snapshots unavailable"
                await asyncio.sleep(60)
            else:
                self.errors.pop("yahoo", None)
                await asyncio.sleep(12)

    def quote_lookup(self, symbol):
        q = self.quotes.get(normalize(symbol))
        return present(q) if q else None

    def quote_at(self, symbol, stamp):
        return self.quote_history.get(symbol, {}).get(stamp) if isinstance(stamp, str) else None

    def snapshot(self, symbols):
        # Cached quotes are display-only. They never enter quote_lookup or execution history.
        result = []
        for symbol in sorted(symbols):
            if symbol in self.quotes:
                result.append(present(self.quotes[symbol]))
            elif self.warehouse and cnkey(symbol):
                if symbol not in self.offline:
                    self.offline[symbol] = self.warehouse.snapshot(symbol, "quote")
                cached = self.offline[symbol]
                if cached:
                    result.append({**present(cached), "stale": True, "data_quality": "cached"})
        return result

    def status(self, symbols, settings):
        bus = getattr(self, "bus", None)
        return {"provider": settings.provider, "provider_errors": dict(self.errors) if settings.quotes else {},
                "missing": sorted(symbols - self.quotes.keys()), "interval_seconds": settings.interval,
                "feeds": bus.summary() if bus else {}}


@asynccontextmanager
async def lifespan(app):
    path = tracking_db()
    if path != ":memory:":
        Path(path).parent.mkdir(parents=True, exist_ok=True)
    async with http_client(timeout=2, trust_env=trust_proxy(),
                           user_agent=FIREWATCH_USER_AGENT) as client, research_client() as research_http:
        app.state.report_index = ReportIndex(None if path == ":memory:" else Path(path).parent / "research-index-cache.json")
        app.state.market = Market(client)
        app.state.market_research = MarketResearch(research_http)
        market_db_path = market_db(path)
        calendar = TradingCalendar(research_http)
        warehouse = WarehouseStore(market_db_path, calendar=calendar) if market_db_path else None
        app.state.warehouse = warehouse
        app.state.market.warehouse = warehouse
        app.state.market_research.warehouse = warehouse
        store = TrackingStore(path)
        app.state.identity = Identity(store.db)
        model_path = model_config(path)
        app.state.local_research = SimpleNamespace(agent_settings=AgentSettings(store.db),
                                                   skill_library=SkillLibrary(store.db),
                                                   model_settings=ModelSettings(model_path))
        user_preferences = {}

        def user_research(owner):
            if owner not in user_preferences:
                model_file = None if path == ":memory:" else Path(path).parent / "users" / owner / "model-settings.json"
                user_preferences[owner] = SimpleNamespace(agent_settings=AgentSettings(store.db, owner),
                                                          skill_library=SkillLibrary(store.db, owner),
                                                          model_settings=ModelSettings(model_file, use_environment=False))
            return user_preferences[owner]

        app.state.user_research = user_research
        app.state.catalog_sync = CatalogSync(CatalogStore(store.db), research_http, client,
                                             auto=catalog_auto(path),
                                             market_research=app.state.market_research)
        app.state.paper = PaperStore(store.db)
        app.state.ledger = LedgerStore(store.db)
        app.state.paper_strategies = PaperStrategies(app.state.paper)
        app.state.station_history = StationHistory(store.db, calendar)
        app.state.portfolio_runs = PortfolioRuns(store.db)
        app.state.evolution = EvolutionEngine(store.db)
        # The stores above create the baseline schema idempotently; record it as migration
        # version 1 and apply any newer ordered migrations on top, transactionally.
        apply_migrations(store.db, TRACKING_MIGRATIONS)
        app.state.workspace_docs = WorkspaceDocsStore(store.db)
        app.state.market_facade = build_default_facade(catalog_store=app.state.catalog_sync.store)
        worker = TrackingWorker(store, Research(app.state.market.quote_lookup), research_http)
        app.state.tracking = worker
        # Live HK/New York ticks and the cross-source sanity check run on their own slower cadence;
        # the one-second loop stays on the batch feed.
        bus = FeedBus(warehouse, client, app.state.market)
        app.state.market.bus = bus
        app.state.feed_bus = bus
        supervisor = Supervisor(base_delay=0.5, max_delay=30.0, max_restarts=5)
        app.state.supervisor = supervisor
        supervisor.add("market", app.state.market.run)
        supervisor.add("tracking-worker", worker.run)
        supervisor.add("station", lambda: run_station(app.state))
        supervisor.add("paper-strategies", lambda: run_paper_strategies(app.state))
        supervisor.add("catalog-sync", app.state.catalog_sync.run)
        supervisor.add("market-regional", lambda: app.state.market.run_regional(app.state.market_research))
        supervisor.add("feed-bus", bus.run)
        if warehouse:
            # Only what the workspace actually watches, plus the benchmark indexes the charts compare against.
            supervisor.add("warehouse-sync", lambda: WarehouseSync(app.state.market_research, warehouse,
                                                                   lambda: set().union(app.state.market.symbols(), INDEX_SYMBOLS)).run())
        # Prewarm the report index in the background so the first user search never pays the
        # remote fetch (~1s) synchronously. Tests run with :memory: and keep the bundled snapshot.
        if path != ":memory:":
            supervisor.add("report-index", app.state.report_index.refresh, kind="oneshot")
        await supervisor.start()
        try:
            yield
        finally:
            await supervisor.stop()
            # A cancelled backfill can leave its write transaction open, which would lock the file
            # for the next process that opens it, so the warehouse handle is released here too.
            if warehouse:
                warehouse.close()
            store.close()
            # Do not leave a closed database handle on the shared app object: endpoints such as
            # portfolio optimization treat identity=None as "no symbol-name DB" and degrade cleanly.
            app.state.identity = None


app = FastAPI(title="Firewatcher", lifespan=lifespan)
app.include_router(identity_router)
app.include_router(tracking_router)
app.include_router(symbol_names_router)
app.include_router(paper_router)
app.include_router(ledger_router)
app.include_router(eod_audit_router)
app.include_router(paper_strategy_router)
app.include_router(models_router)
app.include_router(market_router)
app.include_router(station_router)
app.include_router(catalog_router)
app.include_router(agent_router)
app.include_router(reports_router)
app.include_router(backtest_router)
app.include_router(robustness_router)
app.include_router(quant_integrations_router)
app.include_router(portfolio_router)
app.include_router(evolution_router)
app.include_router(portfolio_optimization_router)
app.include_router(workspace_docs_router)
app.include_router(observatory_router)
app.include_router(asset_router)
app.include_router(stock_intel_router)


@app.get("/health")
async def health():
    market = app.state.market
    supervisor = getattr(app.state, "supervisor", None)
    # HTTP stays 200 even when degraded: the native launcher only treats 200 as a live port.
    ok = supervisor.healthy if supervisor else True
    background = supervisor.status() if supervisor else []
    return {"ok": ok, "subscribers": len(market.subscriptions),
            "provider_errors": dict(market.errors), "interval_seconds": 1,
            "background": background}


@app.get("/api/research-catalog", response_model=dict[str, Any])
async def research_catalog(request: Request):
    skills = [*skill_catalog(), *(skill.entry() for skill in research_preferences(request).skill_library.all() if skill.enabled)]
    return {"sectors": sector_catalog(), "sources": asdict(DataSources()), "skills": skills,
            "source_profiles": [
                {"id": "tencent", "name": "腾讯财经", "mode": "在线行情",
                 "coverage": "A 股、美股、港股的报价与日线 · 部分日股与韩股报价 · A 股分钟线"},
                {"id": "yahoo", "name": "Yahoo Finance", "mode": "补充行情",
                 "coverage": "日经、韩国、新加坡的日线及补充报价"},
                {"id": "dataset", "name": "研究 JSON", "mode": "本地导入",
                 "coverage": "行情与基准 · 官方涨停价 · 分单资金流 · 带来源的财报、市值和合同公告"},
                {"id": "apilot", "name": "AlphaPilot/apilot", "mode": "公开数据目录",
                 "coverage": "美股、A 股与加密永续的拆股复权日线/小时线（可选依赖）"},
            ]}


@app.post("/api/research/screening", response_model=dict[str, Any])
async def imported_screening(request: Request):
    origin = request.headers.get("origin")
    if origin and not LOCAL_ORIGIN.fullmatch(origin):
        raise HTTPException(403, "仅接受本地工作台的研究请求")
    if request.headers.get("content-type", "").split(";")[0].lower().strip() != "application/json":
        raise HTTPException(415, "请提交 JSON 研究数据")
    content = bytearray()
    async for chunk in request.stream():
        if len(content) + len(chunk) > DATASET_MAX_BYTES + 32768:
            raise HTTPException(413, "研究 JSON 文件最大为 32 MiB")
        content.extend(chunk)

    def evaluate(body, question):
        skill, question = resolve_skill(question, SCREENING_ID)
        if skill.id != SCREENING_ID:
            raise ValueError("导入数据仅适用于「吹哨人 A 股选股」技能")
        plan = parse_plan(body.get("plan"))
        rows, cutoff, source, universe_size, tag = stock_dataset(body["dataset"], question, plan=plan)
        result = screening_snapshot(rows, tag, cutoff, provider="dataset", plan=plan)
        return {"skill": BY_ID[SCREENING_ID].title(), "scope": tag,
                "report": screening_report(rows, tag, question, cutoff, file_source=source,
                                           universe_size=universe_size, snapshot=result),
                "artifact": result,
                "records": dataset_records(rows, result)}

    try:
        body = await asyncio.to_thread(json.loads, content)
        question = body.get("question")
        if not isinstance(question, str) or not 1 <= len(question.strip()) <= 4000:
            raise ValueError("请输入本次研究问题")
        refs = await request.app.state.report_index.references(question)
        report = await asyncio.to_thread(evaluate, body, without_references(question, refs))
        report["report"] += bibliography(refs)
        if refs:
            report["report_citations"] = citation_rows(refs)
        return report
    except (json.JSONDecodeError, UnicodeDecodeError) as exc:
        raise HTTPException(422, "无法读取 JSON，请检查文件格式") from exc
    except KeyError as exc:
        raise HTTPException(422, f"研究数据缺少字段 {exc.args[0]}") from exc
    except ValueError as exc:
        raise HTTPException(422, f"研究数据无效 · {str(exc)[:220]}") from exc
    except (TypeError, AttributeError, OverflowError, RecursionError) as exc:
        raise HTTPException(422, "研究数据类型不符合文件格式") from exc


@app.websocket("/ws/ticks")
async def ticks(ws: WebSocket):
    origin = ws.headers.get("origin")
    if origin and not LOCAL_ORIGIN.fullmatch(origin):
        await ws.close(code=1008)
        return
    await ws.accept()
    market = ws.app.state.market
    ident = id(ws)
    market.subscriptions[ident] = set()
    settings = DataSources()
    changed = asyncio.Event()

    async def receive():
        nonlocal settings
        while True:
            msg = await ws.receive_json()
            if not isinstance(msg, dict) or msg.get("type") != "subscribe":
                continue
            symbols = msg.get("symbols")
            if not isinstance(symbols, list) or len(symbols) > 120:
                continue
            try:
                requested = DataSources.parse(msg.get("sources"))
            except ValueError:
                continue
            valid = set()
            if requested.quotes:
                for symbol in symbols:
                    try:
                        valid.add(normalize(symbol))
                    except ValueError:
                        continue
            other = set().union(*(value for key, value in market.subscriptions.items() if key != ident))
            if len(other | valid) <= 120:
                market.subscriptions[ident] = valid
                settings = requested
                changed.set()

    async def send():
        sectors = sector_catalog()
        while True:
            changed.clear()
            symbols = market.subscriptions[ident]
            frame = {"type": "ticks", "quotes": market.snapshot(symbols), "status": market.status(symbols, settings)}
            if sectors is not None:
                frame["sectors"] = sectors
                sectors = None
            await ws.send_json(frame)
            try:
                await asyncio.wait_for(changed.wait(), timeout=settings.interval)
            except TimeoutError:
                pass

    jobs = [asyncio.create_task(receive()), asyncio.create_task(send())]
    try:
        done, _ = await asyncio.wait(jobs, return_when=asyncio.FIRST_COMPLETED)
        for task in done:
            task.result()
    except (WebSocketDisconnect, ValueError, RuntimeError):
        pass
    finally:
        market.subscriptions.pop(ident, None)
        for task in jobs:
            task.cancel()
        await asyncio.gather(*jobs, return_exceptions=True)


register_chat(app, quote_lookup=lambda symbol: app.state.market.quote_lookup(symbol))

CLASSIC_WEB = WORKBENCH.parents[1] / "flutter" / "build" / "web"
if (CLASSIC_WEB / "index.html").is_file() and '<base href="/classic/">' in (CLASSIC_WEB / "index.html").read_text(encoding="utf-8"):
    app.mount("/classic", StaticFiles(directory=CLASSIC_WEB, html=True), name="classic_web")

app.mount("/assets", StaticFiles(directory=WORKBENCH / "assets", check_dir=False), name="workbench_assets")


@app.api_route("/favicon.ico", methods=["GET", "HEAD"], include_in_schema=False)
async def favicon():
    icon = WORKBENCH / "favicon.ico"
    if not icon.is_file():
        raise HTTPException(404)
    return FileResponse(icon, media_type="image/x-icon")


@app.get("/", include_in_schema=False)
async def workbench():
    entry = WORKBENCH / "index.html"
    if not entry.is_file():
        raise HTTPException(503, "Build the workbench with ./dev.sh build.")
    return FileResponse(entry, headers={"Cache-Control": "no-cache"})
