"""Opt-in live A-share smoke check using a temporary warehouse and public symbols."""

import argparse
import asyncio
import json
import sys
import tempfile
from pathlib import Path
from urllib.parse import urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "apps" / "api"))

from fastapi import HTTPException
from firewatch_data import fetch_quotes_chain
from firewatch_http import FIREWATCH_USER_AGENT, http_client, research_client
from firewatch_market import (
    DATA_ERRORS,
    MarketResearch,
    board_of,
    financial_data,
)
from firewatch_sources import normalize, now, present
from firewatch_warehouse import WarehouseStore
from server import Market


def stock(value):
    symbol = normalize(value)
    if not board_of(symbol):
        raise argparse.ArgumentTypeError("Use an A-share stock code, e.g. sz000001")
    return symbol


async def check(symbols, path):
    store = WarehouseStore(path)
    results = {}
    try:
        async with (
            http_client(timeout=2, user_agent=FIREWATCH_USER_AGENT) as quotes,
            research_client() as client,
        ):
            market, research = Market(quotes), MarketResearch(client)
            market.warehouse = research.warehouse = store
            errors = {}
            batch = await fetch_quotes_chain(quotes, symbols, errors, at=now())
            for key in symbols:
                result = results[key] = {}
                if key in batch:
                    market.remember(key, batch[key])
                    tick = present(batch[key])
                    result["quote"] = {
                        field: tick[field]
                        for field in ("as_of", "source", "market_state", "stale")
                    }
                try:
                    async with asyncio.timeout(14):
                        rows, basis, url, _ = await research.series(
                            key, "day", "qfq", now()
                        )
                    result["bars"] = {
                        "count": len(rows),
                        "basis": basis,
                        "last": rows[-1]["time"] if rows else None,
                        "source": urlsplit(url or "").hostname
                        or urlsplit(url or "").scheme
                        or None,
                    }
                except (*DATA_ERRORS, HTTPException) as exc:
                    result["bars_error"] = type(exc).__name__
                try:
                    data = await financial_data(research, key, now())
                    result["reports"] = {
                        "count": len(data["rows"]),
                        "source": data["source"],
                        "latest": data["rows"][0]["report_date"]
                        if data["rows"]
                        else None,
                    }
                except (*DATA_ERRORS, HTTPException) as exc:
                    result["reports_error"] = type(exc).__name__
    finally:
        store.close()

    store = WarehouseStore(path)
    try:
        for key, result in results.items():
            basis = result.get("bars", {}).get("basis")
            history = store.rows(key, basis)
            reports = store.snapshot(key, "fundamentals")
            quote = store.snapshot(key, "quote")
            result["reopened"] = {
                "quote": bool(quote and quote["as_of"] == result["quote"]["as_of"]),
                "bars": bool(
                    history
                    and len(history) == result["bars"]["count"]
                    and history[-1]["time"] == result["bars"]["last"]
                ),
                "reports": bool(
                    reports and len(reports["rows"]) == result["reports"]["count"]
                ),
            }
    finally:
        store.close()
    print(
        json.dumps(
            {"symbols": results, "provider_errors": errors},
            ensure_ascii=False,
            indent=2,
        )
    )
    return (
        0
        if all(
            all(r["reopened"].values()) and r["bars"]["count"] > 1
            for r in results.values()
        )
        else 1
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "symbols", nargs="*", type=stock, default=["sh600519", "sz000001", "bj920001"]
    )
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as work:
        sys.exit(
            asyncio.run(
                check(list(dict.fromkeys(args.symbols)), Path(work) / "market.sqlite3")
            )
        )
