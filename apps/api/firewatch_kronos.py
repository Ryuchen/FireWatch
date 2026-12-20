"""Optional Kronos foundation-model adapter: forecast OHLCV bars from historical K-lines.

Kronos (https://github.com/shiyu-coder/Kronos) is a decoder-only foundation model trained on
financial candlesticks.  This module wraps ``KronosPredictor`` so FireWatch can turn a bar series
into a predicted future series.  All heavy dependencies (torch, transformers, pandas, huggingface_hub)
are imported lazily so the backend starts without them.
"""

import os
import sys
from datetime import datetime, timezone
from math import isfinite


DEFAULT_MODEL = "NeoQuasar/Kronos-small"
DEFAULT_TOKENIZER = "NeoQuasar/Kronos-Tokenizer-base"
DEFAULT_MAX_CONTEXT = 512


def _kronos_repo_path():
    """Return the Kronos repository root used by this adapter.

    The lookup order is:
      1. ``KRONOS_REPO_PATH`` environment variable.
      2. ``apps/api/vendor/Kronos`` next to this file.
    """
    env = os.environ.get("KRONOS_REPO_PATH")
    if env:
        return env
    return os.path.join(os.path.dirname(os.path.abspath(__file__)), "vendor", "Kronos")


def _ensure_kronos_on_path():
    """Add the Kronos repo root to ``sys.path`` if it exists."""
    path = _kronos_repo_path()
    if path and path not in sys.path and os.path.isdir(path):
        sys.path.insert(0, path)


def _import_kronos():
    """Locate Kronos classes from the repo when it is on PYTHONPATH."""
    _ensure_kronos_on_path()
    errors = []
    for module_path in ("model", "kronos.model"):
        try:
            mod = __import__(module_path, fromlist=("Kronos", "KronosTokenizer", "KronosPredictor"))
            return mod.Kronos, mod.KronosTokenizer, mod.KronosPredictor
        except Exception as exc:  # noqa: BLE001
            errors.append(f"{module_path}: {exc}")
    raise RuntimeError(
        "Unable to import Kronos.  Clone https://github.com/shiyu-coder/Kronos "
        "and add its root to PYTHONPATH, then install its requirements.txt. "
        f"Tried: {'; '.join(errors)}"
    )


def kronos_ready():
    """Return True only when both the Kronos repo and its heavy deps are importable."""
    try:
        import pandas as _  # noqa: F401
        import torch as _  # noqa: F401
        _import_kronos()
        return True
    except Exception:  # noqa: BLE001
        return False


def _import_pandas():
    try:
        import pandas as pd
        return pd
    except Exception as exc:  # noqa: BLE001
        raise RuntimeError(
            "Kronos integration requires pandas.  Install it with: pip install pandas"
        ) from exc


def _to_dataframe(bars):
    """Convert FireWatch bar dicts into the Kronos input layout."""
    pd = _import_pandas()
    rows = []
    for bar in bars:
        try:
            at = datetime.fromisoformat(bar["time"]) if isinstance(bar["time"], str) else bar["time"]
            if at.tzinfo is None:
                at = at.replace(tzinfo=timezone.utc)
            rows.append({
                "timestamps": at,
                "open": float(bar["open"]),
                "high": float(bar["high"]),
                "low": float(bar["low"]),
                "close": float(bar["close"]),
                "volume": float(bar.get("volume") or 0),
                "amount": float(bar.get("amount") or bar.get("volume") or 0) * float(bar["close"]),
            })
        except (KeyError, TypeError, ValueError):
            continue
    df = pd.DataFrame(rows).sort_values("timestamps").reset_index(drop=True)
    if df[["open", "high", "low", "close", "volume"]].isnull().any().any():
        raise ValueError("Input bars contain missing OHLCV values")
    return df


def _predict_timestamps(df, pred_len):
    """Build naive future timestamps by repeating the last observed bar interval."""
    if len(df) < 2:
        raise ValueError("Need at least two bars to infer the bar interval")
    deltas = df["timestamps"].diff().dropna()
    if deltas.empty:
        raise ValueError("Cannot infer bar interval from input")
    interval = deltas.iloc[-1]
    last = df["timestamps"].iloc[-1]
    future = [last + interval * (i + 1) for i in range(pred_len)]
    return future


def kronos_forecast(
    bars,
    pred_len,
    *,
    model_id=DEFAULT_MODEL,
    tokenizer_id=DEFAULT_TOKENIZER,
    max_context=DEFAULT_MAX_CONTEXT,
    device=None,
    T=1.0,
    top_p=0.9,
    sample_count=1,
    verbose=False,
):
    """Return a list of predicted FireWatch bars from a historical bar series.

    Args:
        bars: list of FireWatch bar dicts (open/high/low/close/volume/time).
        pred_len: number of future bars to predict.
        model_id: Hugging Face model id for ``Kronos``.
        tokenizer_id: Hugging Face tokenizer id for ``KronosTokenizer``.
        max_context: maximum lookback length (512 for Kronos-small/base).
        device: torch device; auto-detected when None.
        T, top_p, sample_count: sampling parameters passed to ``KronosPredictor``.
        verbose: whether to print prediction progress.

    Returns:
        A list of dicts with ``time``, ``open``, ``high``, ``low``, ``close``,
        ``volume`` and ``amount``.
    """
    if not isinstance(pred_len, int) or pred_len < 1:
        raise ValueError("pred_len must be a positive integer")
    if len(bars) < pred_len + 2:
        raise ValueError(f"Need at least {pred_len + 2} historical bars to forecast {pred_len} bars")

    Kronos, KronosTokenizer, KronosPredictor = _import_kronos()
    pd = _import_pandas()
    df = _to_dataframe(bars)

    available = len(df) - pred_len
    lookback = min(available, max_context)
    x_df = df.loc[:lookback - 1, ["open", "high", "low", "close", "volume", "amount"]]
    x_timestamp = df.loc[:lookback - 1, "timestamps"]
    y_timestamp = pd.Series(_predict_timestamps(df.iloc[:lookback + pred_len - 1], pred_len))

    tokenizer = KronosTokenizer.from_pretrained(tokenizer_id)
    model = Kronos.from_pretrained(model_id)
    predictor = KronosPredictor(model, tokenizer, device=device, max_context=max_context)
    pred_df = predictor.predict(
        df=x_df,
        x_timestamp=x_timestamp,
        y_timestamp=y_timestamp,
        pred_len=pred_len,
        T=T,
        top_p=top_p,
        sample_count=sample_count,
        verbose=verbose,
    )

    out = []
    for timestamp, row in pred_df.iterrows():
        values = {key: float(row[key]) for key in ("open", "high", "low", "close", "volume", "amount")}
        if not all(isfinite(v) for v in values.values()):
            continue
        out.append({
            "time": timestamp.astimezone(timezone.utc).isoformat() if hasattr(timestamp, "astimezone") else str(timestamp),
            **values,
            "source": "kronos",
            "source_url": f"https://huggingface.co/{model_id}",
        })
    return out
