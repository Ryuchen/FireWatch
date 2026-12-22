"""Tests for AI-driven ReAct role loop, hard code gates, lineage, memory and promotion."""

import json
import sqlite3
import unittest
from datetime import date, datetime, timedelta
from types import SimpleNamespace
from unittest.mock import patch
from uuid import uuid4

import httpx
from fastapi.testclient import TestClient

from firewatch_accounts import Identity
from firewatch_models import ModelConfig
from firewatch_paper import PaperStore
from firewatch_paper_strategy import PaperStrategies
from firewatch_portfolio import PortfolioRuns
from server import app
from test_firewatch_portfolio import CALENDAR, bar


FIRST = date(2026, 5, 4)
SYMBOLS = ("sh600017", "sh600018")
BASE = "/api/evolution"


def trend_bars(all_dates, start_day, drift=0.003):
    rows = []
    price = 10.0
    for i, day in enumerate(all_dates):
        phase = i % 24
        if phase in (2, 3, 4, 12, 13, 14):
            change, vol = drift + 0.022, 420
        elif phase in (5, 6, 15, 16, 17):
            change, vol = drift - 0.016, 140
        else:
            change, vol = drift * 0.3, 120
        opening = round(price, 3)
        close = round(price * (1 + change), 3)
        rows.append(bar(day, opening, close, vol))
        price = close
    return rows


def evolution_dataset(start_day, end_day):
    all_dates = []
    cursor = start_day - timedelta(days=200)
    while cursor <= end_day + timedelta(days=5):
        if CALENDAR.is_open(cursor):
            all_dates.append(cursor)
        cursor += timedelta(days=1)
    data = {"sz399107": {"raw": trend_bars(all_dates, start_day, 0.001)}}
    for index, symbol in enumerate(SYMBOLS):
        drift = 0.0045 if index == 0 else 0.003
        rows = trend_bars(all_dates, start_day, drift)
        data[symbol] = {"raw": rows, "qfq": [dict(row) for row in rows]}
    names = dict(zip(SYMBOLS, ("日照港", "上港集团")))
    return data, names


def make_body(*, min_trades=0, max_gens=2, per_gen=2, start_day=None, end_day=None):
    start_day = start_day or FIRST
    end_day = end_day or (start_day + timedelta(days=130))
    data, names = evolution_dataset(start_day, end_day)
    return {
        "goal": "AI 自进化闭环测试目标",
        "symbols": list(SYMBOLS),
        "start": str(start_day),
        "end": str(end_day),
        "dataset": {"data": data, "names": names},
        "config": {
            "max_generations": max_gens,
            "per_generation": per_gen,
            "training_sessions": 25,
            "shadow_sessions": 8,
            "auto_deploy": False,
            "gate": {
                "min_oos_trades": min_trades if min_trades else 3,
                "min_oos_return_pct": 0,
                "min_oos_sharpe": 0,
                "max_oos_drawdown_pct": 15,
                "min_robust_positive_ratio": 0.4,
                "min_stress_return_pct": -2,
                "shadow_min_return_pct": -3,
            },
        },
    }


class FakeModelSettings:
    def __init__(self, config):
        self._config = config

    def current(self):
        return self._config


class ReActMockRouter:
    """Scripted ReAct model server simulating multi-step tool calling via chat completions."""

    def __init__(self):
        self.requests = []
        self.skip_gate_once = False
        self.fail_http_503 = False
        self.reject_critic = False

    def _last_observation(self, messages):
        for m in reversed(messages):
            if m["role"] == "user":
                try:
                    parsed = json.loads(m["content"])
                    if isinstance(parsed, dict) and "observation" in parsed:
                        return parsed["observation"]
                except (ValueError, TypeError):
                    return None
        return None

    def _alpha_spec(self, angle):
        if "均值" in angle:
            rules = {"hold_sessions": 6, "position_pct": 10}
        elif "量价" in angle:
            rules = {"hold_sessions": 3, "position_pct": 11}
        elif "低换手" in angle:
            return {"strategy": {"template": "ma_cross", "parameters": {"fast": 8, "slow": 26}},
                    "plan": {"depth": "standard", "criteria": {}}, "rules": {"hold_sessions": 7, "position_pct": 12},
                    "variant": "top", "entry_day": "daily"}
        else:
            rules = {"hold_sessions": 4, "position_pct": 10}
        return {"strategy": {"template": "breakout", "parameters": {}},
                "plan": {"depth": "standard", "criteria": {}}, "rules": rules,
                "variant": "top", "entry_day": "daily"}

    def reply_for(self, payload):
        messages = payload["messages"]
        system = messages[0]["content"]
        step = sum(1 for m in messages if m["role"] == "assistant") + 1
        role = system.split("[REACT_ROLE:")[1].split("]")[0] if "[REACT_ROLE:" in system else ""

        if role == "cio":
            if "整体复盘" in system:
                if step == 1:
                    return {"thought": "先看各代产出", "action": "get_generation_outcomes", "arguments": {}}
                return {"thought": "复盘", "final": {"overall_assessment": "AI 复盘确认各代轨迹完整。"}}
            if step == 1:
                return {"thought": "先读 Regime", "action": "get_market_regime", "arguments": {}}
            if step == 2:
                return {"thought": "查失败分布", "action": "get_failure_distribution", "arguments": {}}
            return {"thought": "定方向", "final": {"focus_brief": "本轮优先趋势与稳健参数", "risk_stance": "balanced",
                                                  "preferred_templates": ["ma_cross", "breakout"]}}

        if role == "alpha":
            task = json.loads(messages[1]["content"])["task"]
            spec = self._alpha_spec(task["exploration_angle"])
            if step == 1:
                return {"thought": "读模板参数边界", "action": "get_template_parameters", "arguments": {}}
            if step == 2:
                return {"thought": "校验候选参数", "action": "validate_candidate_spec", "arguments": {"candidate": spec}}
            return {"thought": "参数已验证", "final": {"thesis": f"AI 假设 {task['exploration_angle']} 在样本外有效",
                    "falsification": "样本外与硬门控未达标即失效", "spec": spec, "mutation_note": "AI 自主参数提案"}}

        if role == "critic":
            if step == 1:
                return {"thought": "查重", "action": "check_duplicate_in_campaign", "arguments": {}}
            verdict = "reject" if self.reject_critic else "pass"
            return {"thought": "完成审查", "final": {"verdict": verdict, "reasons": ["AI 红队审查意见"], "risks": ["注意回撤"]}}

        if role == "validator":
            obs_history = [m["content"] for m in messages if m["role"] == "user"]
            had_final_error = any("尚未调用 evaluate_hard_gate" in c for c in obs_history)
            if self.skip_gate_once and step == 1 and not had_final_error:
                return {"thought": "想偷懒直接总结", "final": {"summary": "未调工具总结", "observation_note": "skip"}}
            if step == 1 or (self.skip_gate_once and not had_final_error):
                return {"thought": "先跑组合回测", "action": "run_portfolio_backtest", "arguments": {}}
            if self.skip_gate_once and had_final_error and not any("evaluate_hard_gate" in str(c) for c in obs_history[-2:]):
                return {"thought": "被纠正后补调硬门控", "action": "evaluate_hard_gate", "arguments": {}}
            used_tools = [json.loads(m["content"]).get("observation", {}).get("tool")
                          for m in messages if m["role"] == "user" and isinstance(json.loads(m["content"]), dict)
                          if "observation" in json.loads(m["content"])]
            if "run_robustness_and_cost" not in used_tools:
                return {"thought": "测稳健性", "action": "run_robustness_and_cost", "arguments": {}}
            if "evaluate_hard_gate" not in used_tools:
                return {"thought": "调用权威硬门控", "action": "evaluate_hard_gate", "arguments": {}}
            return {"thought": "读取真实门控后总结", "final": {"summary": "AI 验证摘要", "observation_note": "代码门控为准"}}

        if role == "attribution":
            if step == 1:
                action = "get_live_paper_summary" if "get_live_paper_summary" in system else "get_validation_breakdown"
                return {"thought": "读取归因数据", "action": action, "arguments": {}}
            obs = self._last_observation(messages) or {}
            result = obs.get("result") if isinstance(obs, dict) else None
            gate_passed = isinstance(result, dict) and result.get("gate_passed") is True
            mode = ("alpha_confirmed" if gate_passed else "signal_negative") if action_is_validation(result) else "signal_negative"
            return {"thought": "归因", "final": {"failure_mode": mode, "summary": "AI 归因诊断摘要",
                    "lesson": "AI 归因经验总结", "suggested_next_direction": "AI 建议下轮方向"}}

        return {"thought": "未知角色", "final": {"answer": 1}}


def action_is_validation(result):
    return isinstance(result, dict) and "gate_passed" in result


class FakeServerTransport:
    def __init__(self, router):
        self.router = router

    def __call__(self, request):
        payload = json.loads(request.content.decode())
        self.router.requests.append({"path": request.url.path, "payload": payload})
        if self.router.fail_http_503:
            return httpx.Response(503, json={"error": "simulated outage"})
        item = self.router.reply_for(payload)
        return httpx.Response(200, json={"choices": [{"message": {"role": "assistant", "content": json.dumps(item, ensure_ascii=False)}}]})


class GateAndCriticRuleTests(unittest.TestCase):
    def test_gate_is_pure_and_checks_every_threshold(self):
        from firewatch_evolution import DEFAULT_GATE, evaluate_gate
        window = {"start": "2026-01-01", "end": "2026-02-01", "sessions": 20}
        metrics = {
            "train": {"stats": {"return_pct": 12.0, "sells": 10, "drawdown_pct": 3.0}, "sharpe": 1.5},
            "oos": {"stats": {"return_pct": 5.0, "sells": 6, "drawdown_pct": 4.0}, "sharpe": 1.2, "window": window},
            "shadow": {"stats": {"return_pct": 1.0, "sells": 2, "drawdown_pct": 1.5}, "sharpe": 0.8, "window": window},
            "stress": {"return_pct": 1.5}, "robust": {"positive_train_ratio": 0.75},
        }
        cfg = dict(DEFAULT_GATE)
        self.assertTrue(evaluate_gate(metrics, cfg)["passed"])
        self.assertFalse(evaluate_gate(metrics, {**cfg, "max_oos_drawdown_pct": 2.0})["passed"])

    def test_rule_diagnostics_helper_still_reports_warnings(self):
        from firewatch_evolution import _rule_critic
        from firewatch_strategy_definitions import strategy_spec
        extreme = strategy_spec({"plan": {"depth": "standard", "criteria": {"min_rvol": 80}}})
        self.assertEqual(_rule_critic(extreme, "x", set())["verdict"], "reject")


class EvolutionReActFlowTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:", check_same_thread=False)
        self.db.row_factory = sqlite3.Row
        self.db.execute("PRAGMA foreign_keys = ON")
        self.db.execute("CREATE TABLE IF NOT EXISTS catalog_securities (symbol TEXT, name TEXT, market TEXT)")
        self.db.executemany("INSERT INTO catalog_securities VALUES (?, ?, 'CN')",
                            [("sh600017", "日照港"), ("sh600018", "上港集团")])
        self.db.commit()
        self.runs = PortfolioRuns(self.db)
        self.paper = PaperStore(self.db)
        self.paper_strategies = PaperStrategies(self.paper)
        self.touched = ("portfolio_runs", "paper", "paper_strategies", "identity", "station_history",
                        "evolution", "warehouse", "market_research", "catalog_sync", "local_research")
        self.previous = {name: getattr(app.state, name, None) for name in self.touched}
        app.state.portfolio_runs = self.runs
        app.state.paper = self.paper
        app.state.paper_strategies = self.paper_strategies
        app.state.identity = Identity(self.db)
        app.state.station_history = SimpleNamespace(calendar=CALENDAR)
        app.state.evolution = None
        app.state.warehouse = None
        app.state.market_research = None
        app.state.catalog_sync = None
        self.model_cfg = ModelConfig("custom", "https://mock.local/v1", "test-react-model", "key")
        self.fake_settings = FakeModelSettings(self.model_cfg)
        app.state.local_research = SimpleNamespace(model_settings=self.fake_settings)
        self.router = ReActMockRouter()
        self.patcher = patch("firewatch_react.model_client",
                             lambda: httpx.AsyncClient(transport=httpx.MockTransport(FakeServerTransport(self.router))))
        self.patcher.start()
        self.addCleanup(self.patcher.stop)
        self.client = TestClient(app)
        self.addCleanup(self.client.close)
        self.owner = str(uuid4())
        self.headers = {"X-FireWatch-Client": self.owner, "Origin": "http://127.0.0.1:5173"}
        self.params = {"account": "one"}

    def tearDown(self):
        self.client.close()
        for name, value in self.previous.items():
            if value is None and hasattr(app.state, name):
                delattr(app.state, name)
            else:
                setattr(app.state, name, value)
        self.db.close()

    def _create_and_run(self, body):
        body = dict(body)
        body["auto_start"] = True
        response = self.client.post(f"{BASE}/campaigns", json=body, headers=self.headers, params=self.params)
        self.assertEqual(response.status_code, 201, response.text)
        cid = response.json()["campaign"]["id"]
        response = self.client.post(f"{BASE}/campaigns/{cid}/start", json={"wait": True},
                                    headers=self.headers, params=self.params)
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    def test_all_five_roles_are_react_ai_with_traces_and_loop_closes(self):
        body = make_body(max_gens=2, per_gen=2)
        detail = self._create_and_run(body)
        camp = detail["campaign"]
        self.assertEqual(camp["status"], "completed", camp.get("error"))
        self.assertEqual(camp["completed_generations"], 2)
        self.assertEqual(len(detail["hypotheses"]), 4)
        self.assertTrue(all(h["generator"] == "react_ai" for h in detail["hypotheses"]))
        self.assertTrue(all((h.get("model") or {}).get("react_steps", 0) >= 3 for h in detail["hypotheses"]))
        self.assertTrue(all("AI 假设" in h["thesis"] for h in detail["hypotheses"]))
        self.assertTrue(any(m["summary"].startswith("放量突破：AI 归因") or "AI 归因诊断摘要" in m["summary"] for m in detail["memories"]))
        self.assertTrue(all("下一步：" in m["note"] for m in detail["memories"]))

        roles_in_traces = {t["role"] for t in detail["traces"]}
        self.assertTrue({"cio", "alpha", "critic", "validator", "attribution"}.issubset(roles_in_traces),
                        f"expected all 5 role traces, got {roles_in_traces}")
        self.assertTrue(all(t["model"].get("model") == "test-react-model" for t in detail["traces"]))
        self.assertTrue(all(t["tool_calls"] >= 1 for t in detail["traces"] if t["role"] != "cio" or t["steps"] > 2))

        # All requests went to chat completions with multi-turn messages (never raw heuristic).
        self.assertTrue(all(r["path"].endswith("/chat/completions") for r in self.router.requests))
        self.assertTrue(len(self.router.requests) >= 30)

        # Fetch full trace for one validator trace and confirm tool observation steps exist.
        vtrace_meta = next(t for t in detail["traces"] if t["role"] == "validator" and t["status"] == "done")
        tr = self.client.get(f"{BASE}/campaigns/{camp['id']}/traces/{vtrace_meta['id']}",
                             headers=self.headers, params=self.params)
        self.assertEqual(tr.status_code, 200, tr.text)
        steps = tr.json()["trace"]
        actions = [s.get("action") for s in steps if s.get("kind") == "tool_call"]
        self.assertIn("run_portfolio_backtest", actions)
        self.assertIn("evaluate_hard_gate", actions)
        for s in steps:
            if s.get("kind") == "tool_call":
                self.assertIn("thought", s)
                self.assertIn("observation_preview", s)

        # Role cards expose react_ai effective mode when model configured.
        role_modes = {r["id"]: r["effective_mode"] for r in detail["roles"]}
        self.assertTrue(all(mode == "react_ai" for mode in role_modes.values()), str(role_modes))

    def test_validator_react_cannot_finish_without_hard_gate_tool(self):
        self.router.skip_gate_once = True
        body = make_body(max_gens=1, per_gen=1)
        detail = self._create_and_run(body)
        self.assertEqual(detail["campaign"]["status"], "completed", detail["campaign"]["error"])
        vt_meta = next(t for t in detail["traces"] if t["role"] == "validator")
        full = self.client.get(f"{BASE}/campaigns/{detail['campaign']['id']}/traces/{vt_meta['id']}",
                               headers=self.headers, params=self.params).json()["trace"]
        self.assertTrue(any(s.get("kind") == "final_error" for s in full), str(full))
        self.assertTrue(any(s.get("action") == "evaluate_hard_gate" for s in full))

    def test_critic_ai_reject_blocks_backtest(self):
        self.router.reject_critic = True
        body = make_body(max_gens=1, per_gen=2)
        detail = self._create_and_run(body)
        self.assertEqual(detail["campaign"]["status"], "completed", detail["campaign"]["error"])
        self.assertTrue(all(h["status"] == "critic_rejected" for h in detail["hypotheses"]))
        self.assertTrue(all(h["backtest_run_id"] is None for h in detail["hypotheses"]))
        self.assertTrue(all(h["critic"]["mode"] == "react_ai" for h in detail["hypotheses"]))

    def test_model_missing_and_outage_fail_explicitly_without_fake_ai(self):
        # 1) no model configured
        self.fake_settings._config = ModelConfig("custom", "", "", "")
        body = make_body(max_gens=1, per_gen=1)
        detail = self._create_and_run(body)
        self.assertEqual(detail["campaign"]["status"], "failed")
        self.assertIn("未配置可用的大模型", detail["campaign"]["error"])
        self.assertEqual(len(detail["hypotheses"]), 0)

        # 2) model endpoint returns HTTP 503 -> CIO fails fast with error trace preserved
        self.fake_settings._config = self.model_cfg
        self.router.fail_http_503 = True
        body2 = make_body(max_gens=1, per_gen=1)
        detail2 = self._create_and_run(body2)
        self.assertEqual(detail2["campaign"]["status"], "failed")
        self.assertIn("HTTP 503", detail2["campaign"]["error"])
        self.assertTrue(any(t["status"] == "error" and t["role"] == "cio" for t in detail2["traces"]))

        # 3) model recovers -> start again retries incomplete generation and completes
        self.router.fail_http_503 = False
        retry = self.client.post(f"{BASE}/campaigns/{detail2['campaign']['id']}/start", json={"wait": True},
                                 headers=self.headers, params=self.params)
        self.assertEqual(retry.status_code, 200, retry.text)
        self.assertEqual(retry.json()["campaign"]["status"], "completed", retry.json()["campaign"]["error"])

    def test_manual_promote_publishes_version_and_deploys_paper_idempotently(self):
        body = make_body(min_trades=0, max_gens=1, per_gen=2)
        detail = self._create_and_run(body)
        cid = detail["campaign"]["id"]
        self.assertEqual(detail["summary_counts"]["deployed"], 0)
        passed = [h for h in detail["hypotheses"] if h["status"] == "gate_passed"]
        if not passed:
            self.fail(f"expected at least one gate-passed candidate: {[h['run'] and h['run']['gate'] for h in detail['hypotheses']]}")
        candidate = passed[0]
        promote_url = f"{BASE}/campaigns/{cid}/promote"
        first = self.client.post(promote_url, json={"hypothesis_id": candidate["id"]},
                                 headers=self.headers, params=self.params)
        self.assertEqual(first.status_code, 200, first.text)
        payload = first.json()
        self.assertEqual(payload["definition"]["revision"], 1)
        self.assertIn("已部署模拟策略", first.json()["detail"]["campaign"]["summary"])
        self.assertIn("1 个已部署模拟策略", payload["detail"]["campaign"]["summary"])
        ps_id = payload["paper_strategy"]["id"]

        second = self.client.post(promote_url, json={"hypothesis_id": candidate["id"]},
                                  headers=self.headers, params=self.params)
        self.assertEqual(second.status_code, 200, second.text)
        self.assertEqual(second.json()["paper_strategy"]["id"], ps_id)
        self.assertEqual(len(self.paper_strategies.list(self.owner, "one")), 1)
        self.assertEqual(self.runs.definitions.list(self.owner, "one")[0]["spec"], candidate["spec"])

        sync = self.client.post(f"{BASE}/campaigns/{cid}/sync-paper", json={},
                                headers=self.headers, params=self.params)
        self.assertEqual(sync.status_code, 200, sync.text)

        other_del = self.client.delete(f"{BASE}/campaigns/{cid}", headers={"X-FireWatch-Client": str(uuid4())}, params=self.params)
        self.assertEqual(other_del.status_code, 404)
        deleted = self.client.delete(f"{BASE}/campaigns/{cid}", headers=self.headers, params=self.params)
        self.assertEqual(deleted.status_code, 200)
        self.assertEqual(len(self.paper_strategies.list(self.owner, "one")), 1)
        self.assertEqual(len(self.runs.definitions.list(self.owner, "one")), 1)

    def test_campaign_accepts_stock_names_and_rejects_unknown_names(self):
        body = make_body(max_gens=1, per_gen=1)
        body["symbols"] = ["日照港", "上港集团"]
        created = self.client.post(f"{BASE}/campaigns", json=body, headers=self.headers, params=self.params)
        self.assertEqual(created.status_code, 201, created.text)
        camp = created.json()["campaign"]
        self.assertEqual(camp["symbols"], ["sh600017", "sh600018"])
        self.assertEqual(camp["names"], {"sh600017": "日照港", "sh600018": "上港集团"})
        bad = make_body(max_gens=1, per_gen=1)
        bad["symbols"] = ["完全不存在的名称XYZ"]
        rejected = self.client.post(f"{BASE}/campaigns", json=bad, headers=self.headers, params=self.params)
        self.assertEqual(rejected.status_code, 422)
        self.assertIn("完全不存在的名称XYZ", rejected.json()["detail"])

    def test_role_settings_and_input_validation(self):
        ok = self.client.put(f"{BASE}/roles/validator", json={"reasoning_effort": "medium"},
                             headers=self.headers, params=self.params)
        self.assertEqual(ok.status_code, 200, ok.text)
        bad_effort = self.client.put(f"{BASE}/roles/alpha", json={"reasoning_effort": "ultra"},
                                     headers=self.headers, params=self.params)
        self.assertEqual(bad_effort.status_code, 422)
        pure_role = self.client.put(f"{BASE}/roles/cio", json={"use_model": False},
                                    headers=self.headers, params=self.params)
        self.assertEqual(pure_role.status_code, 422)
        bad_origin = self.client.get(f"{BASE}/overview", headers={**self.headers, "Origin": "https://evil.example"},
                                     params=self.params)
        self.assertEqual(bad_origin.status_code, 403)


if __name__ == "__main__":
    unittest.main()
