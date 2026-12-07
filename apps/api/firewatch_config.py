"""Single source of truth for runtime configuration.

Every environment variable FireWatch reads — the FIREWATCH_* operational levers and the
OPENAI_* credentials — is declared here, typed, with its default and a docstring. Readers
are call-time: the environment may change between reads (tests patch it per case), so no
value is cached at import. Path defaults follow the tracking-DB layout under the repo root.
"""

import os
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

DEFAULT_OPENAI_MODEL = "gpt-4.1-mini"


def tracking_db() -> str:
    """FIREWATCH_TRACKING_DB, or <root>/data/tracking.sqlite3. ':memory:' selects in-memory stores."""
    return os.getenv("FIREWATCH_TRACKING_DB") or str(ROOT / "data" / "tracking.sqlite3")


def market_db(tracking: str) -> str | None:
    """FIREWATCH_MARKET_DB, or market.sqlite3 next to the tracking DB; None when tracking is ':memory:'."""
    return os.getenv("FIREWATCH_MARKET_DB") or (None if tracking == ":memory:" else str(Path(tracking).parent / "market.sqlite3"))


def model_config(tracking: str) -> str | None:
    """FIREWATCH_MODEL_CONFIG, or <root>/data/model-settings.json; None when tracking is ':memory:'."""
    raw = os.getenv("FIREWATCH_MODEL_CONFIG")
    if raw:
        return raw
    return str(ROOT / "data" / "model-settings.json") if tracking != ":memory:" else None


def catalog_auto(tracking: str) -> bool:
    """Catalog auto-sync: on unless tracking is ':memory:' or FIREWATCH_CATALOG_AUTO=0."""
    return tracking != ":memory:" and os.getenv("FIREWATCH_CATALOG_AUTO") != "0"


def trust_proxy() -> bool:
    """FIREWATCH_TRUST_PROXY=1 lets the market client inherit system proxy settings."""
    return os.getenv("FIREWATCH_TRUST_PROXY") == "1"


def research_proxy() -> str | None:
    """FIREWATCH_RESEARCH_PROXY for research-side outbound clients; None when unset."""
    return os.getenv("FIREWATCH_RESEARCH_PROXY") or None


def breaker_threshold() -> int:
    """FIREWATCH_BREAKER_THRESHOLD: consecutive failures before a provider circuit opens."""
    return int(os.getenv("FIREWATCH_BREAKER_THRESHOLD", "3"))


def breaker_cooldown() -> float:
    """FIREWATCH_BREAKER_COOLDOWN: seconds a provider circuit stays open before probing again."""
    return float(os.getenv("FIREWATCH_BREAKER_COOLDOWN", "300"))


def provider_priority(provider: str) -> int:
    """FIREWATCH_PRIORITY_<PROVIDER>: lower sorts first in a fallback chain; unparsable values count as 0."""
    raw = os.getenv(f"FIREWATCH_PRIORITY_{provider.upper()}")
    if raw is None:
        return 0
    try:
        return int(raw)
    except ValueError:
        return 0


def openai_api_key() -> str:
    """OPENAI_API_KEY, trimmed; empty when unset."""
    return (os.getenv("OPENAI_API_KEY") or "").strip()


def openai_model() -> str:
    """OPENAI_MODEL, or DEFAULT_OPENAI_MODEL."""
    return os.getenv("OPENAI_MODEL") or DEFAULT_OPENAI_MODEL
