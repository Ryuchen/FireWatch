"""Optional quant-trading-math adapter: tested statistical and risk functions for returns.

qtmath (https://github.com/51bodila/quant-trading-math) exposes 150+ small numpy/scipy functions
covering probability, statistics, portfolio risk, derivatives and execution math.  This module wraps
the parts most useful to FireWatch strategy analytics in a single ``risk_summary`` call.  qtmath is
imported lazily so the backend starts when the library is not installed.
"""

from math import isfinite


def _import_qtmath():
    try:
        import qtmath as qm
        return qm
    except Exception as exc:  # noqa: BLE001
        raise RuntimeError(
            "qtmath is not installed.  Add it with: "
            "pip install git+https://github.com/51bodila/quant-trading-math"
        ) from exc


def _clean_returns(values):
    """Keep finite floats and reject empty inputs."""
    out = [float(v) for v in values if isinstance(v, (int, float)) and isfinite(v)]
    if len(out) < 2:
        raise ValueError("Need at least two finite returns")
    return out


def _equity_curve(returns):
    """Cumulative equity starting at 1.0."""
    equity = [1.0]
    for r in returns:
        equity.append(equity[-1] * (1 + r))
    return equity


def _sample_std(values):
    n = len(values)
    if n < 2:
        return 0.0
    mean = sum(values) / n
    return (sum((v - mean) ** 2 for v in values) / (n - 1)) ** 0.5


def _kelly_from_returns(returns, rf=0.0):
    """Convert a return series to the p/b form used by ``qtmath.kelly_bet_fraction``."""
    excess = [r - rf for r in returns]
    wins = [r for r in excess if r > 0]
    losses = [abs(r) for r in excess if r < 0]
    if not wins or not losses:
        return 0.0
    p = len(wins) / (len(wins) + len(losses))
    b = (sum(wins) / len(wins)) / (sum(losses) / len(losses))
    qm = _import_qtmath()
    return qm.kelly_fraction(p=p, b=b)


def risk_summary(returns, *, risk_free=0.0, periods_per_year=252, confidence=0.95):
    """Compute a compact risk/return summary for a strategy or portfolio return series.

    Args:
        returns: iterable of period returns (e.g. daily log returns as decimals).
        risk_free: per-period risk-free return used by Sharpe.
        periods_per_year: number of periods in a year for annualization.
        confidence: confidence level for VaR/ES (default 95%).

    Returns:
        dict with ``sharpe``, ``annualized_sharpe``, ``kelly_fraction``, ``max_drawdown``,
        ``var``, ``expected_shortfall``, ``volatility_annualized``, ``mean_return``,
        ``sample_count`` and ``source``.
    """
    qm = _import_qtmath()
    clean = _clean_returns(returns)
    mean = sum(clean) / len(clean)
    sigma = _sample_std(clean)

    sharpe = qm.sharpe_ratio(clean, rf=risk_free)
    annual_sharpe = qm.annualize_sharpe(sharpe, periods_per_year=periods_per_year) if periods_per_year else sharpe
    mdd = qm.max_drawdown(_equity_curve(clean))
    var = qm.parametric_var(sigma=sigma, value=1.0, confidence=confidence)
    es = qm.parametric_es(sigma=sigma, value=1.0, confidence=confidence)
    kelly = _kelly_from_returns(clean, rf=risk_free)

    return {
        "sharpe": sharpe,
        "annualized_sharpe": annual_sharpe,
        "kelly_fraction": kelly,
        "max_drawdown": mdd,
        "var": var,
        "expected_shortfall": es,
        "volatility_annualized": sigma * (periods_per_year ** 0.5) if periods_per_year else sigma,
        "mean_return": mean,
        "sample_count": len(clean),
        "source": "qtmath",
        "source_url": "https://github.com/51bodila/quant-trading-math",
    }


def quick_check(returns, *, periods_per_year=252):
    """One-command sanity check for a return series, modelled on ``qtmath-check``.

    Args:
        returns: iterable of period returns.
        periods_per_year: annualization factor.

    Returns:
        dict with verdict, Sharpe, t-stat, max drawdown and Kelly.
    """
    qm = _import_qtmath()
    clean = _clean_returns(returns)
    sharpe = qm.sharpe_ratio(clean)
    t_stat = qm.sharpe_t_stat(sharpe, len(clean))
    mdd = qm.max_drawdown(_equity_curve(clean))
    kelly = _kelly_from_returns(clean)

    required_years = None
    if sharpe and sharpe > 0:
        required_n = (1.96 / sharpe) ** 2
        required_years = required_n / periods_per_year if periods_per_year else required_n

    verdict = "no evidence of edge"
    if sharpe and sharpe > 0 and t_stat and t_stat >= 2:
        verdict = "edge looks real"
    elif sharpe and sharpe > 0:
        verdict = "promising but unproven"

    return {
        "verdict": verdict,
        "sharpe": sharpe,
        "t_stat": t_stat,
        "max_drawdown": mdd,
        "kelly_fraction": kelly,
        "required_years": required_years,
        "source": "qtmath",
    }
