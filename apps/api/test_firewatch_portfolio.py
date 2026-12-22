import json
import sqlite3
import unittest
from contextlib import closing
from datetime import date, datetime, timedelta
from gzip import decompress
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch
from uuid import uuid4

from fastapi import FastAPI
from fastapi.testclient import TestClient

from firewatch_accounts import Identity
from firewatch_catalog import CatalogStore
from firewatch_portfolio import (SINGLE_SAMPLE_ENGINE, PortfolioRuns, backtest_input, compare, fill_warehouse_gaps,
                                 freeze_history, router, walk_forward)
from firewatch_sources import CN
from firewatch_station_history import TradingCalendar
from firewatch_strategy_definitions import strategy_spec
from firewatch_warehouse import WarehouseStore

CALENDAR = TradingCalendar(None)
FIRST = date(2026, 11, 9)
NOW = datetime(2026, 11, 16, 16, tzinfo=CN)
SYMBOLS = ("sh600017", "sh600018")
THIRD = "sh601018"
PORT = "pt02111369"


def archived_port(db):
    catalog = CatalogStore(db)
    with patch("firewatch_catalog.timestamp", return_value="2026-11-06T04:00:00+00:00"):
        catalog.replace_directory("gn", [{"code": PORT, "name": "港口"}])
        catalog.replace_members(PORT, [{"code": SYMBOLS[1], "name": "上港集团"}], "CN")
    with patch("firewatch_catalog.timestamp", return_value="2026-11-09T07:01:00+00:00"):
        catalog.replace_members(PORT, [{"code": SYMBOLS[0], "name": "日照港"}], "CN")
    return catalog


def bar(day, opening=10, close=10, volume=100):
    return {"date": str(day), "open": opening, "close": close, "high": max(opening, close) + .1,
            "low": min(opening, close) - .1, "volume": volume}


def sample(*, blocked=False):
    dates = [FIRST + timedelta(days=offset) for offset in range(-45, 5)]
    dates = [day for day in dates if CALENDAR.is_open(day)]
    data = {"sz399107": {"raw": [bar(day) for day in dates]}}
    for i, symbol in enumerate(SYMBOLS):
        rows = [bar(day) for day in dates if day < FIRST]
        rows += [bar(FIRST, 10, 10.8 if i == 0 else 10.4, 200),
                 bar(FIRST + timedelta(days=1), 11.88 if blocked and i == 0 else 10.3, 10.2),
                 bar(FIRST + timedelta(days=2), 10.2, 10.2),
                 bar(FIRST + timedelta(days=3), 10.2, 10.05),
                 bar(FIRST + timedelta(days=4), 10.05, 10.1)]
        data[symbol] = {"raw": rows, "qfq": [dict(row) for row in rows]}
    return {"start": str(FIRST), "end": str(FIRST + timedelta(days=4)), "capital": "200000",
            "label": "港口", "dataset": {"data": data, "names": dict(zip(SYMBOLS, ("日照港", "上港集团")))}}


def grouped_sample(*, blocked=False, overlap=False):
    payload = sample(blocked=blocked)
    dataset = payload["dataset"]
    dataset["names"][THIRD] = "宁波港"
    dataset["data"][THIRD] = dataset["data"][SYMBOLS[1]]
    dataset["groups"] = [{"name": "港口", "symbols": list(SYMBOLS), "as_of": "2026-11-06"},
                         {"name": "航运", "symbols": [THIRD, SYMBOLS[0]] if overlap else [THIRD]}]
    return payload


def extended_sample():
    payload = sample()
    extra_days = [FIRST + timedelta(days=offset) for offset in range(5, 14)
                  if CALENDAR.is_open(FIRST + timedelta(days=offset))]
    for symbol, record in payload["dataset"]["data"].items():
        extra_rows = [bar(day) for day in extra_days]
        record["raw"].extend(extra_rows)
        if symbol != "sz399107":
            record["qfq"].extend(extra_rows)
    payload["end"] = str(extra_days[-1])
    payload["walk_forward"] = {"training_sessions": 5, "test_sessions": 2}
    return payload


class PortfolioTests(unittest.TestCase):
    def run_sample(self, payload):
        return compare(freeze_history(*backtest_input(payload, CALENDAR, NOW)))

    def test_orders_use_next_open_and_only_the_highest_ranked_signal_in_top_variant(self):
        result = self.run_sample(sample())
        baseline, limited = result["variants"]
        self.assertEqual([(row["symbol"], row["rank"]) for row in result["signals"][str(FIRST)]],
                         [(SYMBOLS[0], 1), (SYMBOLS[1], 2)])
        self.assertEqual([row["date"] for row in baseline["fills"]],
                         ["2026-11-10", "2026-11-10", "2026-11-13", "2026-11-13"])
        self.assertEqual(baseline["fills"][0]["price"], 10.3)
        self.assertEqual([row["symbol"] for row in limited["fills"]], [SYMBOLS[0], SYMBOLS[0]])
        self.assertEqual(limited["stats"]["pnl"], limited["fills"][-1]["realized"])
        self.assertAlmostEqual(limited["stats"]["drawdown_pct"],
                               (20_000_000 - limited["daily"][-1]["equity"]) / 20_000_000 * 100)
        self.assertEqual(limited["decisions"][0]["state"], "rank_skipped")
        self.assertNotEqual(baseline["strategy_version"], limited["strategy_version"])

    def test_top_variant_does_not_replace_a_blocked_first_rank_with_second(self):
        baseline, limited = self.run_sample(sample(blocked=True))["variants"]
        self.assertEqual([row["symbol"] for row in baseline["fills"]], [SYMBOLS[1], SYMBOLS[1]])
        self.assertFalse(limited["fills"])
        self.assertEqual(limited["decisions"][-1]["reason"], "触及模拟开盘保护")

    def test_partial_rank_does_not_promote_a_runner_up_and_old_snapshots_replay_as_saved(self):
        body = grouped_sample()
        body["require_complete_ranking"] = True
        data = body["dataset"]["data"]
        for rows in data[SYMBOLS[0]].values():
            rows[:] = [row for row in rows if row["date"] != str(FIRST)]
        frozen = freeze_history(*backtest_input(body, CALENDAR, NOW))
        report = compare(frozen)
        baseline, limited = report["variants"]
        self.assertEqual(report["rank_gaps"][str(FIRST)], {"港口": [SYMBOLS[0]]})
        self.assertEqual({row["symbol"] for row in baseline["fills"] if row["side"] == "buy"}, {SYMBOLS[1], THIRD})
        self.assertEqual([row["symbol"] for row in limited["fills"] if row["side"] == "buy"], [THIRD])
        self.assertTrue(any(row["symbol"] == SYMBOLS[1] and row["state"] == "rank_unverified"
                            for row in limited["decisions"]))
        legacy = compare({key: value for key, value in frozen.items() if key != "ranking_policy"})
        self.assertNotIn("rank_gaps", legacy)
        self.assertEqual(legacy["variants"][0]["strategy_version"], baseline["strategy_version"])
        self.assertNotEqual(legacy["variants"][1]["strategy_version"], limited["strategy_version"])
        self.assertEqual({row["symbol"] for row in legacy["variants"][1]["fills"] if row["side"] == "buy"},
                         {SYMBOLS[1], THIRD})
        self.assertEqual(self.run_sample({**body, "require_complete_ranking": False}), legacy)
        del body["dataset"]["groups"]
        ungrouped = self.run_sample(body)
        self.assertEqual(ungrouped["rank_gaps"][str(FIRST)], {"所选样本": [SYMBOLS[0]]})
        self.assertEqual(ungrouped["variants"][1]["stats"]["buys"], 0)

    def test_overlapping_winner_can_enter_only_on_the_evidence_of_a_complete_group(self):
        body = grouped_sample(overlap=True)
        body["require_complete_ranking"] = True
        data = body["dataset"]["data"]
        data[SYMBOLS[1]] = {basis: [row for row in rows if row["date"] != str(FIRST)]
                            for basis, rows in data[SYMBOLS[1]].items()}
        result = self.run_sample(body)
        self.assertEqual(result["rank_gaps"][str(FIRST)], {"港口": [SYMBOLS[1]]})
        buys = [row for row in result["variants"][1]["fills"] if row["side"] == "buy"]
        self.assertEqual([(row["symbol"], row["group_ranks"]) for row in buys], [(SYMBOLS[0], {"航运": 1})])

    def test_grouped_variant_allows_a_buy_for_each_concept_from_one_wallet(self):
        baseline, limited = self.run_sample(grouped_sample())["variants"]
        self.assertEqual(baseline["stats"]["buys"], 3)
        buys = [row for row in limited["fills"] if row["side"] == "buy"]
        self.assertEqual([row["symbol"] for row in buys], [SYMBOLS[0], THIRD])
        self.assertEqual([row["group_ranks"] for row in buys], [{"港口": 1}, {"航运": 1}])
        self.assertEqual(buys[-1]["cash"], 20_000_000 - sum(row["amount"] + row["fees"] for row in buys))
        self.assertEqual(limited["decisions"][0]["group_ranks"], {"港口": 2})

    def test_overlapping_winner_uses_both_slots_with_one_order(self):
        grouped = self.run_sample(grouped_sample(overlap=True))
        buys = [row for row in grouped["variants"][1]["fills"] if row["side"] == "buy"]
        self.assertEqual([row["symbol"] for row in buys], [SYMBOLS[0]])
        self.assertEqual(buys[0]["group_ranks"], {"港口": 1, "航运": 1})
        baseline, limited = self.run_sample(grouped_sample(overlap=True, blocked=True))["variants"]
        self.assertEqual(baseline["stats"]["buys"], 2)
        self.assertEqual(limited["fills"], [])
        self.assertEqual(limited["decisions"][-1]["group_ranks"], {"港口": 1, "航运": 1})

    def test_group_snapshot_is_deterministic_and_does_not_silently_drop_members(self):
        payload = grouped_sample()
        original = self.run_sample(payload)
        groups = payload["dataset"]["groups"]
        groups.reverse()
        groups[1]["symbols"].reverse()
        self.assertEqual(self.run_sample(payload), original)
        payload["groups"] = [{"name": "未覆盖样本", "symbols": ["600019.SH"]}]
        with self.assertRaisesRegex(ValueError, "行情文件缺少所选标的 · sh600019"):
            self.run_sample(payload)
        payload["groups"] = [{"name": " 重复 ", "symbols": [SYMBOLS[0]]},
                             {"name": "重复", "symbols": [SYMBOLS[1]]}]
        with self.assertRaisesRegex(ValueError, "名称不能重复"):
            self.run_sample(payload)

    def test_later_bars_do_not_change_frozen_input_or_execution(self):
        payload = sample()
        original = self.run_sample(payload)
        future = bar(FIRST + timedelta(days=7), 99, 99)
        for record in payload["dataset"]["data"].values():
            record["raw"].append(future)
            if "qfq" in record:
                record["qfq"].append(future)
        self.assertEqual(self.run_sample(payload), original)

    def test_integer_and_decimal_json_quotes_produce_the_same_snapshot(self):
        body = sample()
        original = self.run_sample(body)
        for record in body["dataset"]["data"].values():
            for rows in record.values():
                for row in rows:
                    for key in ("open", "high", "low", "close", "volume"):
                        row[key] = float(row[key])
        self.assertEqual(self.run_sample(body), original)

    def test_missing_benchmark_and_unaccounted_corporate_actions_are_explicit(self):
        payload = sample()
        payload["dataset"]["data"]["sz399107"]["raw"].pop()
        with self.assertRaisesRegex(ValueError, "深证 A 指缺少 1 个交易日"):
            self.run_sample(payload)
        payload = sample()
        row = payload["dataset"]["data"][SYMBOLS[0]]["qfq"][-4]
        row.update(open=row["open"] + .1, high=row["high"] + .1, low=row["low"] + .1, close=row["close"] + .1)
        with self.assertRaisesRegex(ValueError, "开盘之间发生复权变化"):
            self.run_sample(payload)

    def test_incomplete_board_lists_every_unusable_stock_before_returning_a_result(self):
        body = grouped_sample()
        data = body["dataset"]["data"]
        data[SYMBOLS[0]] = {"raw": [], "qfq": []}
        data[THIRD] = {**data[THIRD], "qfq": []}
        with self.assertRaisesRegex(ValueError, f"2/3 只.*缺少回测日线.*{SYMBOLS[0]}.*无法对齐.*{THIRD}"):
            self.run_sample(body)

    def test_walk_forward_validates_length_and_dated_membership(self):
        body = extended_sample()
        body["groups"] = [{"name": "港口", "symbols": list(SYMBOLS), "as_of": "2026-11-10"}]
        with self.assertRaisesRegex(ValueError, "成分日期晚于首个训练交易日"):
            backtest_input(body, CALENDAR, datetime(2026, 11, 24, 16, tzinfo=CN))
        body["groups"][0].update(as_of="2026-11-09", observed_at="2026-11-09T15:00:01+08:00")
        with self.assertRaisesRegex(ValueError, "收盘后才同步"):
            backtest_input(body, CALENDAR, datetime(2026, 11, 24, 16, tzinfo=CN))
        del body["groups"][0]["observed_at"]
        body["groups"][0]["as_of"] = "2026-11-06"
        body["walk_forward"]["training_sessions"] = 20
        with self.assertRaisesRegex(ValueError, "至少需要 22 个"):
            backtest_input(body, CALENDAR, datetime(2026, 11, 24, 16, tzinfo=CN))

    def test_api_persists_and_verifies_a_frozen_run_under_its_owner(self):
        with (closing(sqlite3.connect(":memory:", check_same_thread=False)) as db,
              patch("firewatch_portfolio.datetime", wraps=datetime) as clock):
            clock.now.return_value = datetime(2026, 11, 24, 16, tzinfo=CN)
            db.row_factory = sqlite3.Row
            app = FastAPI()
            app.include_router(router)
            app.state.identity = Identity(db)
            app.state.portfolio_runs = PortfolioRuns(db)
            app.state.catalog_sync = SimpleNamespace(store=archived_port(db))
            app.state.station_history = SimpleNamespace(calendar=CALENDAR)
            app.state.warehouse = None
            client = TestClient(app)
            owner = {"X-FireWatch-Client": str(uuid4())}
            other = {"X-FireWatch-Client": str(uuid4())}
            path = "/api/research/portfolio-backtests"
            response = client.post(path, params={"account": "one"}, headers=owner, json=sample())
            self.assertEqual(response.status_code, 200, response.text)
            result = response.json()
            self.assertEqual(set(result["performance"]["variants"]), {"all", "top"})
            archived = db.execute("SELECT result FROM portfolio_runs WHERE id=?", (result["id"],)).fetchone()
            self.assertNotIn("performance", json.loads(decompress(archived[0])))
            saved = f"{path}/{result['id']}"
            self.assertEqual(client.get(saved, params={"account": "one"}, headers=owner).json(), result)
            self.assertEqual(client.get(saved, params={"account": "two"}, headers=owner).status_code, 404)
            self.assertEqual(client.get(saved, params={"account": "one"}, headers=other).status_code, 404)
            self.assertEqual(client.get(path, params={"account": "one"}, headers=other).json(), [])
            self.assertEqual(client.post(saved + "/verify", params={"account": "one"}, headers=owner, json={}).json(),
                             {"verified": True, "input_hash": result["input_hash"]})
            grouped = client.post(path, params={"account": "one"}, headers=owner, json=grouped_sample())
            self.assertEqual(grouped.status_code, 200, grouped.text)
            grouped_run = grouped.json()
            self.assertEqual(grouped_run["engine"], 2)
            self.assertEqual(result["engine"], 1)
            self.assertEqual(client.post(f"{path}/{grouped_run['id']}/verify", params={"account": "one"},
                                         headers=owner, json={}).json(),
                             {"verified": True, "input_hash": grouped_run["input_hash"]})
            validated = client.post(path, params={"account": "one"}, headers=owner, json=extended_sample())
            self.assertEqual(validated.status_code, 200, validated.text)
            walk_run = validated.json()
            self.assertEqual(set(walk_run["performance"]["walk_forward"]), {"walk", "all", "top"})
            self.assertTrue(walk_run["walk_forward"]["folds"])
            self.assertFalse(walk_run["walk_forward"]["fixed_membership_dated"])
            self.assertEqual(walk_run["walk_forward"]["folds"][-1]["test_sessions"], 1)
            self.assertEqual(client.post(f"{path}/{walk_run['id']}/verify", params={"account": "one"},
                                         headers=owner, json={}).json(),
                             {"verified": True, "input_hash": walk_run["input_hash"]})
            dynamic = {**extended_sample(), "groups": [{"catalog_board": PORT}]}
            dated = client.post(path, params={"account": "one"}, headers=owner, json=dynamic)
            self.assertEqual(dated.status_code, 200, dated.text)
            replay = dated.json()
            self.assertEqual(replay["engine"], 3)
            self.assertEqual(replay["groups"][0]["symbols"], list(SYMBOLS))
            self.assertEqual([point["date"] for point in replay["groups"][0]["membership"]], ["2026-11-09", "2026-11-10"])
            self.assertEqual([(row["symbol"], row["rank"], row["group_ranks"]) for row in replay["signals"][str(FIRST)]],
                             [(SYMBOLS[1], 1, {"港口": 1})])
            self.assertEqual([(row["side"], row["symbol"]) for row in replay["variants"][1]["fills"]],
                             [("buy", SYMBOLS[1]), ("sell", SYMBOLS[1])])
            self.assertTrue(replay["walk_forward"]["folds"])
            before_archive = client.post(path, params={"account": "one"}, headers=owner,
                                         json={**dynamic, "start": "2026-11-05"})
            self.assertEqual(before_archive.status_code, 409)
            self.assertIn("最早归档", before_archive.json()["detail"])
            with db:
                db.execute("DELETE FROM catalog_concept_history")
            self.assertEqual(client.post(f"{path}/{replay['id']}/verify", params={"account": "one"}, headers=owner, json={}).json(),
                             {"verified": True, "input_hash": replay["input_hash"]})
            with db:
                app.state.portfolio_runs.delete_account(owner["X-FireWatch-Client"], "one")
            self.assertEqual(client.get(path, params={"account": "one"}, headers=owner).json(), [])


class StrategyTemplateTests(unittest.TestCase):
    def run_template(self, template):
        payload = sample()
        payload["symbols"] = [SYMBOLS[0]]
        for basis in ("raw", "qfq"):
            rows = payload["dataset"]["data"][SYMBOLS[0]][basis]
            if template == "ma_cross":
                rows.insert(0, bar(date(2026, 9, 27), 10, 10, 200))
            for index, row in enumerate(rows):
                day = date.fromisoformat(row["date"])
                if day < FIRST:
                    close = 10
                elif template == "ma_cross":
                    close = 12
                elif template == "rsi_reversion":
                    close = max(2, 30 - index)
                elif day == FIRST:
                    close = 7
                else:
                    opening = 7.5 if day == FIRST + timedelta(days=1) else 10
                    rows[index] = bar(day, opening, 10, 200)
                    continue
                rows[index] = bar(day, close, close, 200)
        definition = {"spec": strategy_spec({"strategy": {"template": template}})}
        return compare(freeze_history(*backtest_input(payload, CALENDAR, NOW, definition=definition)))

    def test_ema_cross_template_enters_on_a_new_cross_and_exposes_factors(self):
        result = self.run_template("ma_cross")
        arm = result["variants"][0]
        self.assertTrue(arm["fills"])
        self.assertEqual(arm["fills"][0]["reason"], "DIF 上穿零轴 · EMA12/EMA26")
        self.assertIn("macd_dif", result["signals"][str(FIRST)][0]["factors"])
        self.assertIn("factor_catalog", result)
        self.assertNotEqual(arm["strategy_version"], self.run_template("rsi_reversion")["variants"][0]["strategy_version"])

    def test_rsi_template_uses_wilder_oversold_rule(self):
        result = self.run_template("rsi_reversion")
        arm = result["variants"][0]
        self.assertTrue(arm["fills"])
        self.assertEqual(arm["fills"][0]["reason"], "RSI14 ≤ 30 · 超卖观察")
        self.assertLessEqual(result["signals"][str(FIRST)][0]["factors"]["rsi14"], 30)

    def test_bollinger_template_exits_when_price_recovers_to_the_middle_band(self):
        result = self.run_template("boll_reversion")
        arm = result["variants"][0]
        self.assertEqual([row["side"] for row in arm["fills"]], ["buy", "sell"])
        self.assertEqual(arm["fills"][1]["reason"], "收盘回到 BOLL 中轨")
        self.assertEqual(arm["fills"][1]["date"], str(FIRST + timedelta(days=2)))

    def test_breakout_template_remains_the_default_without_factor_payload_changes(self):
        result = compare(freeze_history(*backtest_input(sample(), CALENDAR, NOW)))
        self.assertNotIn("factor_catalog", result)
        self.assertNotIn("factors", result["signals"][str(FIRST)][0])


class WalkForwardTests(unittest.TestCase):
    def fixture(self):
        days = [FIRST + timedelta(days=i) for i in range(-3, 17)
                if CALENDAR.is_open(FIRST + timedelta(days=i))]
        sessions = [str(day) for day in days if day >= FIRST]
        records = {symbol: [bar(day) for day in days] for symbol in (*SYMBOLS, THIRD)}
        for i in (2, 3, 4):
            position = days.index(date.fromisoformat(sessions[i]))
            records[SYMBOLS[1]][position] = bar(days[position], 9.5, 9.5)
        history = {"sessions": sessions, "capital": 20_000_000, "benchmark": [bar(day) for day in days],
                   "walk_forward": {"version": 1, "training_sessions": 5, "test_sessions": 3},
                   "instruments": {symbol: {"qfq": [dict(row) for row in rows]} for symbol, rows in records.items()}}
        raw = {symbol: {row["date"]: row for row in rows} for symbol, rows in records.items()}
        signals = {day: {"eligible": 3, "rows": []} for day in sessions}
        for i, symbols in [(0, SYMBOLS), (5, (THIRD,)), (7, SYMBOLS)]:
            day = sessions[i]
            signals[day]["rows"] = [{"state": "confirmed", "symbol": symbol, "date": day, "rank": rank, "prior_high": 9.8}
                                    for rank, symbol in enumerate(symbols, 1)]
        return history, signals, raw

    def test_selection_and_pending_orders_stay_on_their_own_signal_dates(self):
        history, signals, raw = self.fixture()
        result = walk_forward(history, signals, raw, SINGLE_SAMPLE_ENGINE)
        sessions = history["sessions"]
        first, second = result["folds"][:2]
        self.assertEqual((first["selected"], second["selected"]), ("top", "all"))
        self.assertLess(first["training_end"], first["test_start"])
        self.assertLess(second["training_end"], second["test_start"])
        trade_at_boundary = [row for row in result["selected"]["fills"] if row["date"] == second["test_start"]]
        self.assertEqual([(row["symbol"], row["signal_date"]) for row in trade_at_boundary], [(SYMBOLS[0], sessions[7])])
        self.assertEqual(first["end_equity"], second["start_equity"])
        self.assertEqual(result["selected"]["daily"][7 - 5]["positions"], 1)
        self.assertEqual(result["selected"]["daily"][8 - 5]["positions"], 2)
        self.assertTrue(all(row["signal_date"] >= first["test_start"] for row in result["selected"]["fills"]))
        self.assertEqual(sum(fold["pnl"] for fold in result["folds"]), result["selected"]["stats"]["pnl"])
        self.assertEqual([row["date"] for row in result["selected"]["daily"]], sessions[5:])
        self.assertEqual([row["date"] for row in result["alternatives"][0]["daily"]], sessions[5:])

    def test_future_prices_cannot_change_training_or_earlier_validation(self):
        history, signals, raw = self.fixture()
        original = walk_forward(history, signals, raw, SINGLE_SAMPLE_ENGINE)
        day = history["sessions"][8]
        raw[SYMBOLS[0]][day] = bar(day, 10.2, 10.4)
        qfq = history["instruments"][SYMBOLS[0]]["qfq"]
        qfq[next(i for i, row in enumerate(qfq) if row["date"] == day)] = dict(raw[SYMBOLS[0]][day])
        changed = walk_forward(history, signals, raw, SINGLE_SAMPLE_ENGINE)
        self.assertEqual(changed["folds"][0], original["folds"][0])
        for field in ("training_start", "training_end", "selected", "training"):
            self.assertEqual(changed["folds"][1][field], original["folds"][1][field])
        self.assertNotEqual(changed["selected"]["stats"]["pnl"], original["selected"]["stats"]["pnl"])


class PortfolioWarehouseTests(unittest.IsolatedAsyncioTestCase):
    async def test_cold_warehouse_fetches_benchmark_and_each_unique_security_with_matching_basis(self):
        body = grouped_sample(overlap=True)
        dataset = body.pop("dataset")
        body["groups"] = dataset["groups"]
        spec, records = backtest_input(body, CALENDAR, NOW)
        self.assertIsNone(records)
        store = WarehouseStore(":memory:")
        self.addCleanup(store.close)

        async def page(symbol, basis, start, end):
            self.assertLess(start, FIRST)
            self.assertEqual(end, date(2026, 11, 13))
            return [{**row, "time": row["date"]} for row in dataset["data"][symbol][basis]], basis

        research = SimpleNamespace(warehouse_page=AsyncMock(side_effect=page))
        filled = await fill_warehouse_gaps(store, research, spec)
        self.assertEqual(len(filled), 4)
        research.warehouse_page.assert_awaited()
        self.assertEqual(research.warehouse_page.await_count, 7)
        self.assertEqual(compare(freeze_history(spec, filled))["variants"][1]["stats"]["buys"], 1)
        self.assertEqual(await fill_warehouse_gaps(store, research, spec), filled)
        self.assertEqual(research.warehouse_page.await_count, 7)

    async def test_adjusted_request_returning_raw_cannot_seed_a_cached_pair(self):
        payload = sample()
        original = payload.pop("dataset")
        payload["symbols"] = list(SYMBOLS)
        spec, _ = backtest_input(payload, CALENDAR, NOW)
        store = WarehouseStore(":memory:")
        self.addCleanup(store.close)

        async def raw_page(symbol, basis, start, end):
            return [{**row, "time": row["date"]} for row in original["data"][symbol]["raw"]], "raw"

        research = SimpleNamespace(warehouse_page=raw_page)
        records = await fill_warehouse_gaps(store, research, spec)
        self.assertEqual(records[SYMBOLS[0]], {"raw": [], "qfq": []})
        with self.assertRaisesRegex(ValueError, "缺少回测日线"):
            freeze_history(spec, records)
