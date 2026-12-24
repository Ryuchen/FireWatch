"""HTTP endpoints for optional quant research integrations (qtmath, Kronos, apilot status).

Each adapter is imported lazily so the backend starts even when the optional packages
are not installed.  Endpoints return a clear ``availability`` field when a dependency
is missing.
"""
from typing import Any

from fastapi import APIRouter, HTTPException, Request

from firewatch_http import body_for


router = APIRouter(prefix="/api/research/quant")


def _qtmath_available():
    try:
        import qtmath as _  # noqa: F401
        return True
    except Exception:  # pragma: no cover
        return False


def _kronos_available():
    try:
        from firewatch_kronos import kronos_ready  # noqa: F401
        return kronos_ready()
    except Exception:  # pragma: no cover
        return False


def _apilot_available():
    try:
        import apilot as _  # noqa: F401
        return True
    except Exception:  # pragma: no cover
        return False


@router.get("/integrations", response_model=dict[str, Any])
def integration_status():
    """Return availability of optional quant integrations."""
    return {
        "apilot": {"available": _apilot_available(), "source_url": "https://github.com/AlphaPilotHQ/apilot"},
        "qtmath": {"available": _qtmath_available(), "source_url": "https://github.com/51bodila/quant-trading-math"},
        "kronos": {"available": _kronos_available(), "source_url": "https://github.com/shiyu-coder/Kronos"},
    }


@router.post("/qtmath-risk", response_model=dict[str, Any])
async def qtmath_risk(request: Request):
    """Compute a risk/return summary for a return series using quant-trading-math.

    Body: {"returns": [...], "risk_free": 0.0, "periods_per_year": 252, "confidence": 0.95}
    """
    body = await body_for(request, "量化集成")
    if not isinstance(body, dict):
        raise HTTPException(422, "请求体必须是 JSON 对象")
    returns = body.get("returns")
    if not isinstance(returns, list) or len(returns) < 2:
        raise HTTPException(422, "returns 必须是至少包含两个数值的数组")
    try:
        from firewatch_qtmath import risk_summary
    except Exception as exc:  # pragma: no cover
        raise HTTPException(503, f"qtmath 未就绪: {exc}") from exc
    try:
        return risk_summary(
            returns,
            risk_free=float(body.get("risk_free", 0.0)),
            periods_per_year=int(body.get("periods_per_year", 252)),
            confidence=float(body.get("confidence", 0.95)),
        )
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc


@router.post("/qtmath-check", response_model=dict[str, Any])
async def qtmath_check(request: Request):
    """One-command sanity check for a return series, modelled on ``qtmath-check``.

    Body: {"returns": [...], "periods_per_year": 252}
    """
    body = await body_for(request, "量化集成")
    if not isinstance(body, dict):
        raise HTTPException(422, "请求体必须是 JSON 对象")
    returns = body.get("returns")
    if not isinstance(returns, list) or len(returns) < 2:
        raise HTTPException(422, "returns 必须是至少包含两个数值的数组")
    try:
        from firewatch_qtmath import quick_check
    except Exception as exc:  # pragma: no cover
        raise HTTPException(503, f"qtmath 未就绪: {exc}") from exc
    try:
        return quick_check(returns, periods_per_year=int(body.get("periods_per_year", 252)))
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc


@router.post("/kronos-forecast", response_model=dict[str, Any])
async def kronos_forecast(request: Request):
    """Forecast future OHLCV bars from historical K-lines using Kronos.

    Body: {"bars": [...], "pred_len": 12, "model_id": "...", "T": 1.0, "top_p": 0.9}
    """
    body = await body_for(request, "量化集成")
    if not isinstance(body, dict):
        raise HTTPException(422, "请求体必须是 JSON 对象")
    bars = body.get("bars")
    pred_len = body.get("pred_len")
    if not isinstance(bars, list) or len(bars) < 3:
        raise HTTPException(422, "bars 必须是至少包含三根 K 线的数组")
    if not isinstance(pred_len, int) or pred_len < 1:
        raise HTTPException(422, "pred_len 必须是正整数")
    try:
        from firewatch_kronos import kronos_forecast as forecast
    except Exception as exc:  # pragma: no cover
        raise HTTPException(503, f"Kronos 未就绪: {exc}") from exc
    try:
        return {
            "forecast": forecast(
                bars,
                pred_len,
                model_id=body.get("model_id", "NeoQuasar/Kronos-small"),
                tokenizer_id=body.get("tokenizer_id", "NeoQuasar/Kronos-Tokenizer-base"),
                max_context=int(body.get("max_context", 512)),
                T=float(body.get("T", 1.0)),
                top_p=float(body.get("top_p", 0.9)),
                sample_count=int(body.get("sample_count", 1)),
            ),
        }
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
