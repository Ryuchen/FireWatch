import os
import unittest
from datetime import date, datetime, timedelta
from unittest.mock import patch

from fastapi.testclient import TestClient

from firewatch_plan import parse_plan
from firewatch_screening import SCREENING_ID, boards_in_window, screening_report, screening_snapshot
from firewatch_skills import BY_ID, catalog, resolve_skill
from server import app
MODEL = {"OPENAI_API_KEY": "test-key", "OPENAI_MODEL": "fixture"}



class ResearchSkillTests(unittest.TestCase):
    def test_catalog_and_explicit_command(self):
        skill, message = resolve_skill("/突破 崇达技术", "trend")
        self.assertEqual((skill.id, message), ("breakout", "崇达技术"))
        self.assertEqual(resolve_skill("/trend", None)[1], BY_ID["trend"].prompt)
        self.assertEqual({item["id"] for item in catalog()}, {SCREENING_ID, "reports", "trend", "breakout", "sector", "review"})
        self.assertEqual(resolve_skill("$firewatcher-stock-screening 002815", None)[0].id, SCREENING_ID)
        self.assertEqual(resolve_skill("/选股 002815", None)[0].id, SCREENING_ID)
        with self.assertRaises(ValueError):
            resolve_skill("普通问题", "unknown")

    def test_screening_templates_retain_a_filtered_watchlist_and_explicit_tickers_win(self):
        async def collect(research, client, symbols, sources):
            return [{"symbol": symbol} for symbol in symbols]

        with patch.dict(os.environ, MODEL), TestClient(app) as client, patch("firewatch_chat.Research.evidence", collect):
            skill = next(item for item in client.get("/api/research-catalog").json()["skills"] if item["id"] == SCREENING_ID)
            self.assertEqual(len(skill["workflows"]), 6)
            with client.websocket_connect("/ws/chat") as socket:
                for workflow in skill["workflows"]:
                    request = {"type": "ask", "locale": "zh", "skill": SCREENING_ID, "events": True,
                               "message": workflow["prompt"], "symbols": ["sz002815", "sz002463"],
                               "watch_sector": "PCB", "plan": {"depth": workflow["depth"]}}
                    socket.send_json(request)
                    stage = socket.receive_json()
                    self.assertEqual(stage["scope"], "自选池 · PCB（非全市场）")
                    self.assertEqual(stage["symbols"], request["symbols"])
                    while (frame := socket.receive_json())["type"] not in ("done", "error"):
                        pass
                    self.assertEqual(frame["type"], "done", frame)
                socket.send_json({**request, "message": "确认分支条件", "mind_pool": True})
                stage = socket.receive_json()
                self.assertEqual((stage["scope"], stage["symbols"]), ("脑图标的（非全市场）", request["symbols"]))
                while (frame := socket.receive_json())["type"] not in ("done", "error"):
                    pass
                self.assertEqual(frame["type"], "done", frame)
                socket.send_json({**request, "message": "只筛选 002916", "mind_pool": True})
                stage = socket.receive_json()
                self.assertEqual((stage["scope"], stage["symbols"]), ("指定标的", ["sz002916"]))
                while (frame := socket.receive_json())["type"] not in ("done", "error"):
                    pass

    def test_longest_verified_streak_keeps_missing_days_out_of_consecutive_runs(self):
        days = [f"2026-11-{day:02}" for day in (23, 24, 25, 26, 27)]
        rows = [{"date": day, "close": 11, "limit_up": 11} for day in (days[0], days[1], days[3])]
        rows.append({"date": days[4], "close": 10.99, "limit_up": 11})
        result = boards_in_window(rows, days)
        self.assertEqual(result["boards"], [days[0], days[1], days[3]])
        self.assertEqual(result["missing"], [days[2]])
        self.assertEqual(result["longest"], 2)
        self.assertIsNone(boards_in_window([], days)["longest"])

    def test_breakout_distinguishes_price_and_volume_confirmation(self):
        row = {"symbol": "sz002815", "daily_date": "2026-11-27", "breakout": {"latest": {
            "close": 11, "prior_high": 10, "close_breakout": True, "relative_volume": 1.2,
            "volume_confirmed": False,
        }}}
        report = BY_ID["breakout"].report([row], "指定标的")
        self.assertIn("收盘突破，量比未达阈值", report)
        self.assertIn("量比 1.20 倍", report)
        self.assertIn("复核价位 10.00", report)

    def test_sector_excludes_misaligned_and_unavailable_samples(self):
        def sample(symbol, day):
            return {"symbol": symbol, "daily_date": day, "breakout": {"latest": {
                "close_breakout": True, "volume_confirmed": True, "relative_volume": 1.7,
            }}}
        report = BY_ID["sector"].report([
            sample("sz002815", "2026-11-27"), sample("sz002463", "2026-11-26"), {"symbol": "sz300476"},
        ], "PCB 样本")
        self.assertIn("可比较样本 1/3", report)
        self.assertIn("1. sz002815", report)
        self.assertIn("未纳入排序 · sz002463、sz300476", report)

    def test_websocket_skill_uses_only_enabled_channels_and_streams_report(self):
        calls = []

        async def collect(research, client, symbols, sources):
            calls.append((symbols, sources))
            return [{"symbol": symbol} for symbol in symbols]

        with patch.dict(os.environ, MODEL), TestClient(app) as client, patch("firewatch_chat.Research.evidence", collect):
            listing = client.get("/api/research-catalog").json()["skills"]
            self.assertEqual(len(listing), 6)
            with client.websocket_connect("/ws/chat") as socket:
                socket.send_json({"type": "ask", "id": "selected", "locale": "zh", "events": True,
                                  "skill": "breakout", "message": "分析崇达", "sources": {"quotes": False}})
                observing = socket.receive_json()
                self.assertEqual(observing["skill"]["id"], "breakout")
                self.assertEqual(observing["channels"], ["daily"])
                evidence = socket.receive_json()
                self.assertEqual(evidence["records"][0]["status"], "unavailable")
                self.assertEqual(socket.receive_json()["mode"], "skill")
                chunks = []
                while (frame := socket.receive_json())["type"] == "delta":
                    chunks.append(frame["text"])
                self.assertEqual(frame["type"], "done")
                self.assertIn("【量价突破】", "".join(chunks))
                self.assertIn("日线样本不足", "".join(chunks))

            with client.websocket_connect("/ws/chat") as socket:
                socket.send_json({"type": "ask", "id": "disabled", "locale": "zh",
                                  "message": "/trend 崇达技术", "sources": {"intraday": False}})
                self.assertIn("分钟 K 线", socket.receive_json()["error"])
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][0], ["sz002815"])
        self.assertFalse(calls[0][1].intraday)

    def test_replay_preserves_original_symbols_and_rejects_unavailable_version(self):
        calls = []

        async def collect(research, client, symbols, sources):
            calls.append(symbols)
            return [{"symbol": symbol} for symbol in symbols]

        request = {"type": "ask", "id": "replay", "locale": "zh", "events": True,
                   "skill": "sector", "message": "/sector 比较 PCB 板块",
                   "symbols": ["sz002463", "sz002815"], "replay_version": "1.0"}
        with patch.dict(os.environ, MODEL), TestClient(app) as client, patch("firewatch_chat.Research.evidence", collect):
            with client.websocket_connect("/ws/chat") as socket:
                socket.send_json(request)
                stage = socket.receive_json()
                self.assertEqual(stage["symbols"], request["symbols"])
                self.assertEqual(stage["scope"], "原研究股票池")
                while (frame := socket.receive_json())["type"] not in ("done", "error"):
                    pass
                self.assertEqual(frame["type"], "done", frame)
                socket.send_json({**request, "replay_version": "0.1"})
                self.assertIn("技能版本目前不可用", socket.receive_json()["error"])
        self.assertEqual(calls, [request["symbols"]])

    def test_full_skill_prioritizes_named_ticker_and_discloses_missing_evidence(self):
        calls = []

        async def collect(research, client, symbols, sources):
            calls.append(symbols)
            return [{"symbol": symbol} for symbol in symbols]

        with patch.dict(os.environ, MODEL), TestClient(app) as client, patch("firewatch_chat.Research.evidence", collect):
            with client.websocket_connect("/ws/chat") as socket:
                socket.send_json({"type": "ask", "id": "screen", "locale": "zh", "events": True,
                                  "artifacts": True,
                                  "message": "/screen 比较 PCB 里的 002815 连板、资金和合同",
                                  "symbols": ["sz000158"], "sector": "封测"})
                stage = socket.receive_json()
                self.assertEqual(stage["skill"]["id"], SCREENING_ID)
                self.assertEqual(stage["scope"], "指定标的")
                self.assertEqual(socket.receive_json()["records"][-1]["channel"], "benchmark")
                self.assertEqual(socket.receive_json()["stage"], "writing")
                artifact = socket.receive_json()
                self.assertEqual(artifact["type"], "artifact")
                self.assertEqual((artifact["artifact"]["eligible"], artifact["artifact"]["total"]), (0, 1))
                self.assertEqual(artifact["artifact"]["rows"][0]["reason"], "未取得已完成日线")
                chunks = []
                while (frame := socket.receive_json())["type"] not in ("done", "error"):
                    if frame["type"] == "delta":
                        chunks.append(frame["text"])
                self.assertEqual(frame["type"], "done", frame)
                report = "".join(chunks)
                self.assertIn("连板未知", report)
                self.assertIn("分单资金流未知", report)
                self.assertIn("基本面证据待核验", report)
        self.assertEqual(calls, [["sz002815"]])

    def test_plan_separates_failed_checks_from_unknown_and_retains_rank(self):
        day = "2026-11-27"

        def evidence(symbol, rvol, bullish_known):
            return {"symbol": symbol, "daily_date": day, "breakout": {"latest": {
                "relative_volume": rvol, "volume_confirmed": True, "close_breakout": True,
            }}, "intraday": {"intervals": {
                str(index): {"strict_multihead": value, "last_bar": {"time": day + "T15:00"}}
                for index, value in enumerate(bullish_known)
            }}}

        data = [evidence("sz002815", 1.5, [True, True, True]),
                evidence("sz002463", 1.8, [True, None, None]),
                evidence("sz002916", 1.3, [True, True, True]),
                {"symbol": "sh688183"}]
        plan = parse_plan({"depth": "deep", "criteria": {"min_rvol": 1.5, "min_bullish": 2}})
        now = datetime.fromisoformat(day + "T15:30:00+08:00")
        snapshot = screening_snapshot(data, "PCB 样本", now, plan=plan)
        self.assertEqual(snapshot["selection"], {"pass": 1, "fail": 1, "unknown": 2})
        by_symbol = {row["symbol"]: row for row in snapshot["rows"]}
        self.assertEqual(by_symbol["sz002463"]["match_reasons"], ["缺少足够分钟周期证据"])
        self.assertEqual(by_symbol["sz002916"]["match"], "fail")
        self.assertEqual(by_symbol["sh688183"]["match"], "unknown")
        report = screening_report(data, "PCB 样本", "比较 PCB", now, snapshot=snapshot)
        self.assertIn("候选前 1 · sz002815", report)
        self.assertIn("金叉观察窗口", report)

    def test_light_plan_keeps_rerun_stock_pool_and_omits_minute_channel(self):
        calls = []

        async def collect(research, client, symbols, sources):
            calls.append((symbols, sources))
            return [{"symbol": symbol} for symbol in symbols]

        plan = {"depth": "light", "criteria": {"breakout": "confirmed"}}
        with patch.dict(os.environ, MODEL), TestClient(app) as client, patch("firewatch_chat.Research.evidence", collect):
            with client.websocket_connect("/ws/chat") as socket:
                request = {"type": "ask", "id": "plan", "locale": "zh", "events": True, "artifacts": True,
                           "message": "/选股 比较 PCB 板块", "skill": SCREENING_ID, "replay_version": "1.0",
                           "symbols": ["sz002463"], "plan": plan}
                socket.send_json(request)
                observing = socket.receive_json()
                self.assertEqual(observing["symbols"], ["sz002463"])
                self.assertEqual(observing["channels"], ["quotes", "daily"])
                frames = {}
                while (frame := socket.receive_json())["type"] not in ("done", "error"):
                    frames[frame["type"]] = frame
                self.assertEqual(frame["type"], "done", frame)
                self.assertEqual(frames["artifact"]["artifact"]["plan"], plan)
                socket.send_json({**request, "plan": {"depth": "light", "criteria": {"min_bullish": 2}}})
                self.assertIn("多头周期条件", socket.receive_json()["error"])
        self.assertEqual(len(calls), 1)
        self.assertFalse(calls[0][1].intraday)

    def test_imported_dataset_filters_scope_and_confirms_daily_breakout(self):
        days = [(date(2026, 10, 1) + timedelta(days=n)).isoformat() for n in range(22)]
        daily = [{"date": day, "open": 10, "close": 10, "high": 10.5, "low": 9.5, "volume": 100} for day in days]
        daily[-2].update(close=11, high=11.1, volume=150)
        daily[-1].update(close=12, high=12.1, volume=200)
        benchmark = [dict(row, close=10, high=10.5, volume=100) for row in daily]
        flow = [{"time": f"{days[-1]}T09:45:00", "super_large": 8, "large": -3, "medium": 0, "small": -5}]
        data = {"as_of": f"{days[-1]}T10:00:00+08:00", "source": "测试输入", "benchmark_daily": benchmark,
                "instruments": {"sz002815": {"daily": daily, "daily_adjustment": "raw",
                                            "minute_flow": flow, "flow_unit": "元",
                                            "limit_rows": [{"date": days[-2], "close": 11, "limit_up": 11}],
                                            "trading_dates": days[-2:]},
                                "sz000158": {"daily": daily[:-2]}}}
        payload = {"dataset": data, "question": "/选股 比较 002815、002463，复盘资金与连板",
                   "plan": {"criteria": {"min_rvol": 1.5}}}
        with TestClient(app) as client, patch("firewatch_chat.Research.evidence", side_effect=AssertionError):
            ref = next(iter(app.state.report_index.items.values()))
            payload["question"] += f" 《{ref['title']}》[[report:{ref['id']}]]"
            response = client.post("/api/research/screening", json=payload)
            self.assertEqual(response.status_code, 200, response.text)
            result = response.json()
            self.assertIn(ref["url"], result["report"])
            self.assertEqual(result["report_citations"][0]["id"], ref["id"])
            self.assertEqual(result["scope"], "指定标的 · 导入文件")
            self.assertIn(f"最近可核验日线 {days[-2]}", result["report"])
            self.assertIn("确认放量收盘突破", result["report"])
            self.assertIn("量比 1.50 倍", result["report"])
            self.assertIn("+10.00 个百分点", result["report"])
            self.assertIn("已核验 1 板", result["report"])
            self.assertIn("窗口内已核验最长 1 板", result["report"])
            self.assertIn("导入文件缺少该标的", result["report"])
            artifact = result["artifact"]
            self.assertEqual((artifact["provider"], artifact["total"], artifact["eligible"]), ("dataset", 2, 1))
            ranked, excluded = artifact["rows"]
            self.assertEqual((ranked["symbol"], ranked["rank"], ranked["state"], ranked["rvol"]),
                             ("sz002815", 1, "confirmed", 1.5))
            self.assertEqual((excluded["symbol"], excluded["state"]), ("sz002463", "excluded"))
            self.assertEqual((ranked["match"], excluded["match"]), ("pass", "unknown"))
            self.assertNotIn("sz000158", result["report"])
            self.assertTrue(all(row["provider"] == "dataset" for row in result["records"]))
            self.assertEqual(next(row["date"] for row in result["records"] if row["channel"] == "flow"),
                             f"{days[-1]}T09:45:00+08:00")
            self.assertEqual(client.post("/api/research/screening", json={**payload, "question": "/trend"}).status_code, 422)
            self.assertEqual(client.post("/api/research/screening", json=payload,
                                         headers={"Origin": "https://example.com"}).status_code, 403)

    def test_imported_fundamentals_compare_same_date_and_preserve_contract_stage(self):
        def source(title, time):
            return {"title": title, "url": "https://issuer.example/report", "published_at": time}

        def financials(day, ttm, *, filed="2026-10-30T19:00:00+08:00"):
            return {
                "period_end": "2026-09-30", "filing": source("三季报", filed),
                "ttm_adjusted_profit_cny": ttm,
                "adjusted_profit_cny": 120_000_000,
                "prior_year_adjusted_profit_cny": 100_000_000,
                "latest_quarter_adjusted_profit_cny": 50_000_000,
                "operating_cash_flow_cny": 80_000_000, "cash_capex_cny": 50_000_000,
                "receivables_cny": 20_000_000, "flags": ["consolidation_change"],
                "market_cap": {"date": day, "amount_cny": 2_000_000_000,
                               "source": source("A 股收盘市值表", f"{day}T15:15:00+08:00")},
            }

        cutoff = "2026-11-27T17:00:00+08:00"
        claims = [
            {"stage": "award", "subject": "项目甲", "amount_cny": 3_000_000,
             "source": source("中标结果公告", "2026-11-27T16:00:00+08:00")},
            {"stage": "signed", "subject": "未来披露", "amount_cny": 1_000_000,
             "source": source("未来合同公告", "2026-11-27T18:30:00+08:00")},
        ]
        data = {"as_of": cutoff, "instruments": {
            "sz002815": {"fundamentals": financials("2026-11-27", 100_000_000), "contracts": claims},
            "sz002463": {"fundamentals": financials("2026-11-27", 200_000_000)},
            "sz002916": {"fundamentals": financials("2026-11-27", -1_000_000)},
            "sh688183": {"fundamentals": financials("2026-11-26", 200_000_000)},
            "sh603228": {"fundamentals": financials("2026-11-27", 100_000_000, filed="2026-11-27T16:00:00+08:00")},
        }}
        with TestClient(app) as client:
            response = client.post("/api/research/screening", json={"dataset": data,
                                  "question": "横评 TTM PE、CFO、财报和合同"})
            self.assertEqual(response.status_code, 200, response.text)
            result = response.json()
            report = result["report"]
        self.assertIn("PE 20.00 倍", report)
        self.assertIn("PE 10.00 倍", report)
        self.assertIn("PE N/M", report)
        self.assertIn("同比 +20.00% · 最近单季占 TTM 50.00%", report)
        self.assertIn("两者差额 3,000.00 万元", report)
        self.assertIn("合并范围变化", report)
        self.assertIn("同日同财报期估值横评 · 2026-11-27 / 2026-09-30 · 正盈利 2/3 只", report)
        self.assertIn("样本 PE 中位数 15.00 倍", report)
        self.assertNotIn("同日同财报期估值横评 · 2026-11-26", report)
        self.assertIn("估值口径待核验 · 财报披露晚于估值日收盘", report)
        self.assertIn("中标 · 项目甲 · 该阶段已披露金额 300.00 万元", report)
        self.assertIn("中标结果公告 · 2026-11-27T16:00+08:00 · https://issuer.example/report", report)
        self.assertNotIn("未来披露", report)
        self.assertNotIn("已签约", report)
        self.assertLess(report.index("基本面与合同证据"), report.index("排除 sz002815"))
        records = result["records"]
        filing = next(item for item in records if item["channel"] == "filing" and item["symbol"] == "sz002815")
        self.assertEqual((filing["provider"], filing["context"], filing["date"]),
                         ("dataset", "财报期末 2026-09-30", "2026-10-30T19:00:00+08:00"))
        contract, = [item for item in records if item["channel"] == "contract"]
        self.assertEqual((contract["title"], contract["context"], contract["url"]),
                         ("中标结果公告", "中标 · 项目甲", "https://issuer.example/report"))
        self.assertFalse(any(item["channel"] == "market_cap" and item["symbol"] == "sh603228" for item in records))

    def test_oversized_dataset_import_returns_413(self):
        with TestClient(app) as client:
            body = b'{"dataset": {"as_of": "' + b"x" * (34 * 1024 * 1024) + b'"}}'
            response = client.post("/api/research/screening", content=body,
                                   headers={"content-type": "application/json"})
            self.assertEqual(response.status_code, 413)
            self.assertIn("32 MiB", response.json()["detail"])
