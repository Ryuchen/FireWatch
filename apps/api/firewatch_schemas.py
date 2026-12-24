"""Pydantic response contracts for the core FireWatch HTTP routes.

Every model inherits from FireWatchResponseModel, which sets extra="allow": fields the
backend returns but this module does not declare are passed through untouched instead of
being filtered out. Declared fields use the narrowest type that is provably stable across
every branch of the route (strict bools, sqlite INTEGER columns as int, TEXT columns as
str); anything whose JSON type can vary or is unknown is typed Any so Pydantic never
coerces a value into a different type or rejects a valid response.
"""

from typing import Any

from pydantic import BaseModel, ConfigDict


class FireWatchResponseModel(BaseModel):
    """Base for all response models: unknown fields survive unchanged."""

    model_config = ConfigDict(extra="allow")


class OkResponse(FireWatchResponseModel):
    ok: bool


class AuthSessionResponse(FireWatchResponseModel):
    ok: bool
    session: str


class AccountDetailResponse(FireWatchResponseModel):
    id: str
    name: str
    broker: str
    buy_bps: Any
    sell_bps: Any
    minimum: int
    stocks: list[dict[str, Any]] = []
    has_reference: bool


class SessionWorkspaceResponse(FireWatchResponseModel):
    user: dict[str, Any] | None = None
    accounts: list[AccountDetailResponse] = []


class PortfolioItemResponse(FireWatchResponseModel):
    id: str
    name: str
    stocks: list[dict[str, Any]] = []


class PortfoliosResponse(FireWatchResponseModel):
    portfolios: list[PortfolioItemResponse] = []


class TrackingRunMetaResponse(FireWatchResponseModel):
    id: int
    trigger: str
    status: str
    due_at: str | None = None
    started_at: str | None = None
    finished_at: str | None = None
    trading_date: str | None = None
    error: str | None = None
    has_result: bool


class TrackingTaskResponse(FireWatchResponseModel):
    id: str
    title: str
    schedule: dict[str, Any]
    enabled: bool
    next_at: str | None = None
    question: str
    symbols: list[str] = []
    skill_version: str
    plan: Any = None
    sources: dict[str, Any] = {}
    last_run: TrackingRunMetaResponse | None = None


class RunHistoryResponse(FireWatchResponseModel):
    runs: list[TrackingRunMetaResponse] = []
    before: int | None = None


class RunResultResponse(FireWatchResponseModel):
    task: TrackingTaskResponse
    run: TrackingRunMetaResponse
    result: Any = None


class PaperWalletResponse(FireWatchResponseModel):
    currency: str
    initial: int
    cash: int
    realized: int
    net_contributions: int


class PaperPositionResponse(FireWatchResponseModel):
    symbol: str
    currency: str
    quantity: int
    basis: int


class PaperDailyActivityResponse(FireWatchResponseModel):
    day: str
    trades: list[dict[str, Any]] = []
    income: int


class PaperFillResponse(FireWatchResponseModel):
    id: int
    currency: str
    symbol: str
    side: str
    quantity: int
    price: str
    fee: int
    amount: int
    realized: int | None = None
    filled_at: str
    note: str
    anchor: str
    quote_as_of: str | None = None


class PaperFillsPageResponse(FireWatchResponseModel):
    fills: list[PaperFillResponse] = []
    next: int | None = None
    through: int | None = None


class PaperClosuresPageResponse(FireWatchResponseModel):
    closures: list[dict[str, Any]] = []
    next: int | None = None
    through: int | None = None


class PaperTransfersPageResponse(FireWatchResponseModel):
    items: list[dict[str, Any]] = []
    next: int | None = None
    through: int | None = None


class PaperWalletSnapshotResponse(FireWatchResponseModel):
    wallets: list[dict[str, Any]] = []
    items: list[dict[str, Any]] = []
    next: int | None = None


class PaperSnapshotResponse(FireWatchResponseModel):
    wallets: list[PaperWalletResponse] = []
    positions: list[PaperPositionResponse] = []
    daily: dict[str, PaperDailyActivityResponse] = {}
    fills: list[PaperFillResponse] = []
    next: int | None = None


class PaperChainStateResponse(FireWatchResponseModel):
    bound: bool
    broker: dict[str, Any] | None = None
    wallet: PaperWalletSnapshotResponse
    account: PaperSnapshotResponse


class PortfolioRunSummaryResponse(FireWatchResponseModel):
    id: str
    created: str
    label: str
    start: str
    end: str
    strategy_label: str | None = None


class StrategyDefinitionResponse(FireWatchResponseModel):
    name: str
    id: str
    revision: int
    created: str
    spec: Any = None
    source: Any = None


class DefinitionsCatalogResponse(FireWatchResponseModel):
    defaults: dict[str, Any]
    versions: list[StrategyDefinitionResponse] = []
    templates: dict[str, Any] = {}
    factor_catalog: list[dict[str, Any]] = []


class PortfolioRunDetailResponse(FireWatchResponseModel):
    id: str
    created: str
    engine: int | str
    label: str
    start: str
    end: str
    performance: dict[str, Any]
    variants: list[dict[str, Any]] = []
    walk_forward: dict[str, Any] | None = None


class SensitivitySummaryResponse(FireWatchResponseModel):
    id: str
    created: str
    config: dict[str, Any]


class SensitivityArchivedResponse(FireWatchResponseModel):
    id: str
    created: str


class SensitivityVerifyResponse(FireWatchResponseModel):
    verified: bool
    input_hash: str


class SensitivityTraceResponse(FireWatchResponseModel):
    strategy_version: Any = None
    fills: list[dict[str, Any]] = []
    decisions: list[dict[str, Any]] = []
    rank_gaps: dict[str, Any] | None = None


class StrategyPublicResponse(FireWatchResponseModel):
    id: str
    run: str
    variant: str
    label: str
    version: str
    symbols: int
    historical_groups: int
    sizing_rules: dict[str, Any] = {}
    definition: dict[str, Any] | None = None


class StrategyPlanResponse(FireWatchResponseModel):
    id: str
    signal_day: str
    execution_day: str
    orders: list[dict[str, Any]] = []
    outcome: Any = None
    executed_at: str | None = None
    all_cancelled: bool
    can_cancel: bool
    can_execute: bool
    expired: bool


class PlanStatusResponse(FireWatchResponseModel):
    status: str
    partial_plan: bool
    signal_day: str
    execution_day: str
    message: str | None = None
    retry_at: str | None = None


class PlanExecutionResponse(FireWatchResponseModel):
    id: str
    revision: int | None = None
    as_of: str
    matching: str | None = None
    cash_before: int
    cash_after: int
    orders: list[dict[str, Any]] = []


class WorkspaceDocsListResponse(FireWatchResponseModel):
    documents: list[dict[str, Any]] = []


class WorkspaceDocResponse(FireWatchResponseModel):
    key: str
    value: Any = None
    revision: int
    updated_at: str | None = None
