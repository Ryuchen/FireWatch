"""Bounded strategy self-evolution loop: role ledger, hard gates, lineage, paper promotion and memory feedback.

P0 closes the loop without letting a model grade itself: Alpha proposes L1 strategy specs,
a critic screens before compute, the existing deterministic backtest and robustness engines
produce measurements, a code-only gate decides promotion eligibility, and attribution writes
evidence-linked memory cards that feed the next generation. Real orders never leave simulation.
"""
from typing import Any

import asyncio
from datetime import timedelta
from gzip import compress, decompress
from hashlib import sha256
from math import isfinite, sqrt
import json
from uuid import UUID, uuid4

from fastapi import APIRouter, HTTPException, Request
from starlette.concurrency import run_in_threadpool

from firewatch_accounts import research_preferences
from firewatch_factors import strategy_catalog
from firewatch_http import body_for
from firewatch_performance import ANNUALIZATION_SESSIONS
from firewatch_plan import DEFAULT_PLAN
from firewatch_portfolio import (
    BENCHMARK, backtest_input, benchmark_return, build_signals, compare, encoded,
    fill_warehouse_gaps, freeze_history, parse_date, replay, strategy_engine, symbols_for,
)
from firewatch_robustness import robustness_config, run_grid
from firewatch_sensitivity import scenario_rules
from firewatch_station_history import CLOSE
from firewatch_strategy_definitions import RULES, execution_rules, strategy_spec
from firewatch_strategy_performance import performance_report as paper_performance_report
from firewatch_paper_strategy import last_closed_session, now_cn
from firewatch_tracking import local_client
from firewatch_symbol_names import names_for_symbols, resolve_tokens
from firewatch_react import ReactAgentError, ReactTool, run_react_agent


router = APIRouter(prefix="/api/evolution", tags=["evolution"])

ROLE_CATALOG = [
    {"id": "cio", "name": "CIO 总调度", "layer": "决策编排", "llm_capable": True,
     "default_effort": "high", "default_use_model": True,
     "description": "AI 驱动 ReAct 智能体：调用工具读取 Regime、历史经验与团队复盘，制定每代研究重点与风险取向。"},
    {"id": "alpha", "name": "Alpha 研究员", "layer": "假设生成", "llm_capable": True,
     "default_effort": "high", "default_use_model": True,
     "description": "AI 驱动 ReAct 智能体：自主检索经验、上轮结果与模板边界，调用参数校验工具自纠后提出假设。"},
    {"id": "critic", "name": "红队审查官", "layer": "独立审查", "llm_capable": True,
     "default_effort": "high", "default_use_model": True,
     "description": "AI 驱动 ReAct 智能体：调用查重、规则诊断与历史失败工具独立审查候选，不受研究员推理过程干扰。"},
    {"id": "validator", "name": "回测验证器", "layer": "验证调度", "llm_capable": True,
     "default_effort": "medium", "default_use_model": True,
     "description": "AI 驱动 ReAct 智能体：决定并调用回测、稳健性、成本压力与硬门控工具完成验证并解读结果。"},
    {"id": "attribution", "name": "归因分析师", "layer": "复盘与记忆", "llm_capable": True,
     "default_effort": "medium", "default_use_model": True,
     "description": "AI 驱动 ReAct 智能体：调用指标拆解、模拟盘表现与相似经验工具，产出归因结论与下一轮改进建议。"},
]
ROLE_IDS = {role["id"] for role in ROLE_CATALOG}
EFFORTS = ("", "low", "medium", "high")
TEMPLATES = ("breakout", "ma_cross", "rsi_reversion", "boll_reversion")
TEMPLATE_LABELS = {key: value["label"] for key, value in strategy_catalog().items()}
TERMINAL_HYPOTHESIS_STATUSES = {"critic_rejected", "gate_passed", "gate_failed", "error", "ai_error"}

DEFAULT_GATE = {
    "min_oos_trades": 3,
    "min_oos_return_pct": 0.0,
    "min_oos_sharpe": 0.0,
    "max_oos_drawdown_pct": 15.0,
    "min_robust_positive_ratio": 0.4,
    "min_stress_return_pct": -2.0,
    "shadow_min_return_pct": -3.0,
}
GATE_RULES = {
    "min_oos_trades": ("int", 0, 1000),
    "min_oos_return_pct": ("num", -100, 100),
    "min_oos_sharpe": ("num", -5, 10),
    "max_oos_drawdown_pct": ("num", 1, 100),
    "min_robust_positive_ratio": ("num", 0, 1),
    "min_stress_return_pct": ("num", -100, 100),
    "shadow_min_return_pct": ("num", -100, 100),
}
CAMPAIGN_DEFAULTS = {"max_generations": 3, "per_generation": 2, "training_sessions": 50, "shadow_sessions": 15,
                     "capital": 200000, "auto_deploy": False}


class EvolutionValidation(ValueError):
    pass


def fingerprint(spec):
    return sha256(encoded(spec)).hexdigest()


def parse_gate_config(raw):
    if raw is None:
        return dict(DEFAULT_GATE)
    if not isinstance(raw, dict) or raw.keys() - DEFAULT_GATE.keys():
        raise EvolutionValidation("晋级门控包含未知字段")
    merged = {**DEFAULT_GATE, **raw}
    for key, value in merged.items():
        kind, low, high = GATE_RULES[key]
        if kind == "int":
            if type(value) is not int or not low <= value <= high:
                raise EvolutionValidation(f"门控参数 {key} 须为 {low} 至 {high} 的整数")
        elif type(value) not in (int, float) or not isfinite(value) or not low <= value <= high:
            raise EvolutionValidation(f"门控参数 {key} 须在 {low} 至 {high} 之间")
        merged[key] = int(value) if kind == "int" else float(value)
    return merged


def annualized_sharpe(daily, capital):
    if not daily or capital <= 0:
        return None
    returns = []
    previous = capital
    for row in daily:
        equity = row.get("equity")
        if not isinstance(equity, (int, float)) or equity <= 0 or previous <= 0:
            continue
        returns.append(equity / previous - 1)
        previous = equity
    if len(returns) < 2:
        return None
    mean_r = sum(returns) / len(returns)
    variance = sum((r - mean_r) ** 2 for r in returns) / (len(returns) - 1)
    if variance <= 0:
        return None
    return round(mean_r / sqrt(variance) * sqrt(ANNUALIZATION_SESSIONS), 6)


def regime_from_bars(bars, source="本地仓库 · 深证 A 指"):
    ordered = sorted((row for row in (bars or []) if isinstance(row.get("close"), (int, float)) and row["close"] > 0),
                     key=lambda row: row["date"])
    if len(ordered) < 21:
        return {"tag": "unknown", "label": "基准样本不足", "as_of": ordered[-1]["date"] if ordered else None,
                "benchmark": BENCHMARK, "source": source}
    window = ordered[-21:]
    closes = [row["close"] for row in window]
    ret_20d = (closes[-1] / closes[0] - 1) * 100
    changes = [closes[i] / closes[i - 1] - 1 for i in range(1, len(closes))]
    mean_c = sum(changes) / len(changes)
    variance = sum((c - mean_c) ** 2 for c in changes) / (len(changes) - 1)
    vol_20d = sqrt(max(variance, 0)) * sqrt(ANNUALIZATION_SESSIONS) * 100
    if ret_20d >= 3 and vol_20d < 35:
        tag, label = "trend_up", "趋势走强"
    elif ret_20d <= -3:
        tag, label = "trend_down", "趋势走弱"
    elif vol_20d >= 30:
        tag, label = "volatile_range", "高波震荡"
    else:
        tag, label = "calm_range", "低波震荡"
    return {"tag": tag, "label": label, "ret_20d_pct": round(ret_20d, 4), "vol_20d_pct": round(vol_20d, 4),
            "as_of": window[-1]["date"], "benchmark": BENCHMARK, "source": source}





def _rule_critic(hypothesis_spec, fingerprint_value, known_fingerprints):
    veto, warnings = [], []
    if fingerprint_value in known_fingerprints:
        veto.append("与本轮/历史已测参数组合完全相同，重复检验会放大选择偏差")
    criteria = hypothesis_spec["plan"]["criteria"]
    rvol = criteria.get("min_rvol")
    if rvol is not None and rvol > 50:
        veto.append(f"最低量比阈值 {rvol:g} 极端苛刻，样本极易枯竭")
    rules = hypothesis_spec["rules"]
    if rules["reserve_pct"] < rules["position_pct"]:
        warnings.append("现金保留比例低于单笔目标仓位，实际建仓笔数可能低于设定持仓数")
    if rules["hold_sessions"] <= 3 and rules["position_pct"] >= 20:
        warnings.append("短持有期叠加大单笔仓位，换手与滑点侵蚀需重点观察压力测试")
    if rules["position_pct"] >= 25 and rules["positions"] >= 6:
        warnings.append("组合目标敞口较高，若启用回撤约束需留意风险上限")
    verdict = "reject" if veto else "pass"
    return {"verdict": verdict, "veto_reasons": veto, "warnings": warnings, "mode": "rule_engine", "model_review": None}


def evaluate_gate(metrics, config):
    oos = metrics["oos"]
    shadow = metrics["shadow"]
    checks = [
        {"key": "min_oos_trades", "label": "样本外已平仓卖出笔数",
         "passed": oos["stats"]["sells"] >= config["min_oos_trades"],
         "value": oos["stats"]["sells"], "threshold": f"≥ {config['min_oos_trades']}"},
        {"key": "min_oos_return_pct", "label": "样本外净收益率%",
         "passed": oos["stats"]["return_pct"] > config["min_oos_return_pct"],
         "value": oos["stats"]["return_pct"], "threshold": f"> {config['min_oos_return_pct']:g}"},
        {"key": "min_oos_sharpe", "label": "样本外年化 Sharpe",
         "passed": oos["sharpe"] is not None and oos["sharpe"] >= config["min_oos_sharpe"],
         "value": oos["sharpe"], "threshold": f"≥ {config['min_oos_sharpe']:g}"},
        {"key": "max_oos_drawdown_pct", "label": "样本外最大回撤%",
         "passed": oos["stats"]["drawdown_pct"] <= config["max_oos_drawdown_pct"],
         "value": oos["stats"]["drawdown_pct"], "threshold": f"≤ {config['max_oos_drawdown_pct']:g}"},
        {"key": "min_robust_positive_ratio", "label": "训练期参数邻域正收益占比",
         "passed": metrics["robust"]["positive_train_ratio"] >= config["min_robust_positive_ratio"],
         "value": metrics["robust"]["positive_train_ratio"], "threshold": f"≥ {config['min_robust_positive_ratio']:g}"},
        {"key": "min_stress_return_pct", "label": "双倍成本压力下样本外收益%",
         "passed": metrics["stress"]["return_pct"] >= config["min_stress_return_pct"],
         "value": metrics["stress"]["return_pct"], "threshold": f"≥ {config['min_stress_return_pct']:g}"},
        {"key": "shadow_min_return_pct", "label": "末端留出影子窗口收益%",
         "passed": shadow["stats"]["return_pct"] >= config["shadow_min_return_pct"],
         "value": shadow["stats"]["return_pct"], "threshold": f"≥ {config['shadow_min_return_pct']:g}"},
    ]
    failed = [c for c in checks if not c["passed"]]
    reasons = [f"{c['label']} 实测 {c['value'] if c['value'] is not None else '数据不足'}（要求 {c['threshold']}）" for c in failed]
    sharpe = oos["sharpe"] if oos["sharpe"] is not None else -2.0
    score = round(2.0 * sharpe + 0.15 * oos["stats"]["return_pct"] + 0.1 * shadow["stats"]["return_pct"]
                  + 2.0 * metrics["robust"]["positive_train_ratio"] - 0.05 * oos["stats"]["drawdown_pct"], 6)
    return {"passed": not failed, "score": score, "checks": checks, "reasons": reasons,
            "policy": "code-hard-gate-v1"}


FAILURE_LABELS = {
    "alpha_confirmed": "信号机制得到验证", "none": "通过全部门控",
    "insufficient_trades": "样本外交易笔数不足", "signal_negative": "信号样本外净收益不足或跑输成本",
    "overfit_oos_decay": "训练期有效但样本外失效（过拟合衰减）", "drawdown_excess": "样本外回撤超出风险预算",
    "robustness_fragile": "参数邻域稳健性脆弱（孤立尖峰）", "cost_sensitive": "成本翻倍后收益被费用吞噬",
    "shadow_decay": "近期留出窗口表现恶化", "data_or_engine_error": "数据覆盖或回测引擎校验未通过",
}
FAILURE_MODES = tuple(FAILURE_LABELS.keys())


def _clean_text(value, fallback, limit=300):
    if isinstance(value, str) and value.strip():
        return value.strip()[:limit]
    return fallback


def attribution_facts(hypothesis, metrics, gate):
    template = hypothesis["spec"]["strategy"]["template"]
    variant = hypothesis["spec"]["variant"]
    pattern_key = f"{template}:{variant}"
    outcome = "success" if gate.get("passed") else "failure"
    oos = (metrics or {}).get("oos", {}).get("stats", {})
    closed = int(oos.get("sells") or 0)
    confidence = round(min(0.95, 0.4 + 0.1 * min(closed, 5)), 3)
    return {"pattern_key": pattern_key, "outcome": outcome, "confidence": confidence,
            "sample_count": max(1, closed),
            "evidence": {"windows": (metrics or {}).get("windows", {}),
                         "benchmark_oos_pct": (metrics or {}).get("benchmark_oos_pct"),
                         "failed_checks": [c["key"] for c in gate.get("checks", []) if not c.get("passed", True)]}}


def _now_iso():
    return now_cn().isoformat()


class EvolutionStore:
    def __init__(self, db):
        self.db = db
        self.db.executescript("""
            CREATE TABLE IF NOT EXISTS evolution_campaigns (
                id TEXT PRIMARY KEY, client TEXT NOT NULL, account TEXT NOT NULL, goal TEXT NOT NULL,
                symbols TEXT NOT NULL, start TEXT NOT NULL, end TEXT NOT NULL, capital INTEGER NOT NULL,
                config TEXT NOT NULL, dataset BLOB, status TEXT NOT NULL, stage TEXT NOT NULL,
                completed_generations INTEGER NOT NULL DEFAULT 0, champion_id TEXT,
                summary TEXT NOT NULL DEFAULT '', error TEXT,
                created_at TEXT NOT NULL, updated_at TEXT NOT NULL, finished_at TEXT
            );
            CREATE INDEX IF NOT EXISTS evolution_campaigns_owner ON evolution_campaigns(client, account, created_at DESC);
            CREATE TABLE IF NOT EXISTS evolution_hypotheses (
                id TEXT PRIMARY KEY, campaign TEXT NOT NULL REFERENCES evolution_campaigns(id) ON DELETE CASCADE,
                client TEXT NOT NULL, account TEXT NOT NULL, generation INTEGER NOT NULL, parent_id TEXT,
                seq INTEGER NOT NULL, template TEXT NOT NULL, spec TEXT NOT NULL, thesis TEXT NOT NULL,
                falsification TEXT NOT NULL, generator TEXT NOT NULL, model TEXT, regime TEXT NOT NULL,
                critic TEXT, status TEXT NOT NULL, fingerprint TEXT NOT NULL, created_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS evolution_hypotheses_campaign ON evolution_hypotheses(campaign, generation, seq);
            CREATE TABLE IF NOT EXISTS evolution_runs (
                id TEXT PRIMARY KEY, campaign TEXT NOT NULL REFERENCES evolution_campaigns(id) ON DELETE CASCADE,
                hypothesis TEXT NOT NULL REFERENCES evolution_hypotheses(id) ON DELETE CASCADE,
                client TEXT NOT NULL, account TEXT NOT NULL, kind TEXT NOT NULL, backtest_run TEXT,
                definition_id TEXT, definition_revision INTEGER, definition_name TEXT, paper_strategy TEXT,
                metrics TEXT NOT NULL, gate TEXT, status TEXT NOT NULL, created_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS evolution_runs_campaign ON evolution_runs(campaign, created_at);
            CREATE INDEX IF NOT EXISTS evolution_runs_hypothesis ON evolution_runs(hypothesis);
            CREATE TABLE IF NOT EXISTS evolution_memories (
                id TEXT PRIMARY KEY, campaign TEXT NOT NULL REFERENCES evolution_campaigns(id) ON DELETE CASCADE,
                hypothesis TEXT REFERENCES evolution_hypotheses(id) ON DELETE SET NULL,
                client TEXT NOT NULL, account TEXT NOT NULL, regime_tag TEXT NOT NULL, pattern_key TEXT NOT NULL,
                outcome TEXT NOT NULL, failure_mode TEXT NOT NULL, summary TEXT NOT NULL, note TEXT NOT NULL DEFAULT '',
                evidence TEXT NOT NULL, confidence REAL NOT NULL, sample_count INTEGER NOT NULL,
                created_at TEXT NOT NULL, expires_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS evolution_memories_owner ON evolution_memories(client, account, created_at DESC);
            CREATE TABLE IF NOT EXISTS evolution_role_settings (
                client TEXT NOT NULL, account TEXT NOT NULL, role TEXT NOT NULL,
                reasoning_effort TEXT NOT NULL DEFAULT '', use_model INTEGER NOT NULL DEFAULT 1,
                PRIMARY KEY(client, account, role)
            );
            CREATE TABLE IF NOT EXISTS evolution_agent_traces (
                id TEXT PRIMARY KEY, campaign TEXT NOT NULL REFERENCES evolution_campaigns(id) ON DELETE CASCADE,
                client TEXT NOT NULL, account TEXT NOT NULL, role TEXT NOT NULL, generation INTEGER NOT NULL,
                hypothesis TEXT, run_id TEXT, status TEXT NOT NULL, model TEXT NOT NULL,
                steps INTEGER NOT NULL, tool_calls INTEGER NOT NULL, trace TEXT NOT NULL,
                final TEXT, error TEXT, created_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS evolution_agent_traces_campaign ON evolution_agent_traces(campaign, generation, role);
        """)
        if "names" not in {row[1] for row in self.db.execute("PRAGMA table_info(evolution_campaigns)")}:
            self.db.execute("ALTER TABLE evolution_campaigns ADD COLUMN names TEXT NOT NULL DEFAULT '{}'")
        self.db.commit()

    def create_campaign(self, client, account, body, dataset):
        cid = str(uuid4())
        stamp = _now_iso()
        dataset_blob = compress(encoded(dataset), mtime=0) if dataset is not None else None
        with self.db:
            self.db.execute(
                "INSERT INTO evolution_campaigns(id,client,account,goal,symbols,start,end,capital,config,dataset,names,"
                "status,stage,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (cid, client, account, body["goal"], json.dumps(body["symbols"], ensure_ascii=False),
                 body["start"], body["end"], body["capital"], json.dumps(body["config"], ensure_ascii=False),
                 dataset_blob, json.dumps(body.get("names", {}), ensure_ascii=False), "ready", "idle", stamp, stamp))
        return self.get_campaign(client, account, cid)

    def get_campaign(self, client, account, campaign_id):
        row = self.db.execute("SELECT * FROM evolution_campaigns WHERE id=? AND client=? AND account=?",
                              (campaign_id, client, account)).fetchone()
        if row is None:
            raise HTTPException(404, "找不到该账户的进化计划")
        return self._campaign_row(row, include_dataset=False)

    def campaign_status(self, campaign_id):
        row = self.db.execute("SELECT status FROM evolution_campaigns WHERE id=?", (campaign_id,)).fetchone()
        return row["status"] if row else None

    def _campaign_row(self, row, include_dataset=False):
        out = {"id": row["id"], "client": row["client"], "account": row["account"], "goal": row["goal"],
               "symbols": json.loads(row["symbols"]), "names": json.loads(row["names"] or "{}"),
               "start": row["start"], "end": row["end"],
               "capital": row["capital"], "config": json.loads(row["config"]), "status": row["status"],
               "stage": row["stage"], "completed_generations": row["completed_generations"],
               "champion_id": row["champion_id"], "summary": row["summary"], "error": row["error"],
               "created_at": row["created_at"], "updated_at": row["updated_at"], "finished_at": row["finished_at"],
               "has_dataset": row["dataset"] is not None}
        if include_dataset:
            out["dataset"] = json.loads(decompress(row["dataset"])) if row["dataset"] is not None else None
        return out

    def internal_campaign(self, campaign_id):
        row = self.db.execute("SELECT * FROM evolution_campaigns WHERE id=?", (campaign_id,)).fetchone()
        if row is None:
            raise HTTPException(404, "找不到进化计划")
        return self._campaign_row(row, include_dataset=True)

    def delete_campaign(self, client, account, campaign_id):
        self.get_campaign(client, account, campaign_id)
        with self.db:
            for table in ("evolution_memories", "evolution_runs", "evolution_hypotheses", "evolution_agent_traces"):
                self.db.execute(f"DELETE FROM {table} WHERE campaign=? AND client=? AND account=?",
                                (campaign_id, client, account))
            self.db.execute("DELETE FROM evolution_campaigns WHERE id=? AND client=? AND account=?",
                            (campaign_id, client, account))

    def update_campaign(self, campaign_id, **fields):
        allowed = {"status", "stage", "completed_generations", "champion_id", "summary", "error", "finished_at"}
        fields["updated_at"] = _now_iso()
        keys = [k for k in fields if k in allowed or k == "updated_at"]
        if keys:
            assignments = ", ".join(f"{k}=?" for k in keys)
            with self.db:
                self.db.execute(f"UPDATE evolution_campaigns SET {assignments} WHERE id=?",
                                (*[fields[k] for k in keys], campaign_id))

    def list_campaigns(self, client, account):
        rows = self.db.execute("SELECT * FROM evolution_campaigns WHERE client=? AND account=? "
                               "ORDER BY created_at DESC LIMIT 30", (client, account)).fetchall()
        return [self._campaign_row(row) for row in rows]

    def save_hypothesis(self, client, account, campaign_id, generation, seq, item):
        hid = str(uuid4())
        fp = fingerprint(item["spec"])
        with self.db:
            self.db.execute(
                "INSERT INTO evolution_hypotheses(id,campaign,client,account,generation,parent_id,seq,template,spec,"
                "thesis,falsification,generator,model,regime,status,fingerprint,created_at) "
                "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (hid, campaign_id, client, account, generation, item.get("parent_id"), seq,
                 item["spec"]["strategy"]["template"], json.dumps(item["spec"], ensure_ascii=False),
                 item["thesis"], item["falsification"], item["generator"],
                 json.dumps(item["model"], ensure_ascii=False) if item.get("model") is not None else None,
                 json.dumps(item["regime"], ensure_ascii=False), "proposed", fp, _now_iso()))
        return hid

    def update_hypothesis(self, hypothesis_id, **fields):
        allowed = {"critic", "status"}
        updates = {}
        for key, value in fields.items():
            if key in allowed:
                updates[key] = json.dumps(value, ensure_ascii=False) if key == "critic" else value
        if updates:
            assignments = ", ".join(f"{k}=?" for k in updates)
            with self.db:
                self.db.execute(f"UPDATE evolution_hypotheses SET {assignments} WHERE id=?",
                                (*updates.values(), hypothesis_id))

    def _hypothesis_row(self, row):
        return {"id": row["id"], "campaign_id": row["campaign"], "generation": row["generation"],
                "parent_id": row["parent_id"], "seq": row["seq"], "template": row["template"],
                "spec": json.loads(row["spec"]), "thesis": row["thesis"], "falsification": row["falsification"],
                "generator": row["generator"], "model": json.loads(row["model"]) if row["model"] else None,
                "regime": json.loads(row["regime"]), "critic": json.loads(row["critic"]) if row["critic"] else None,
                "status": row["status"], "fingerprint": row["fingerprint"], "created_at": row["created_at"]}

    def get_hypothesis(self, client, account, campaign_id, hypothesis_id):
        row = self.db.execute("SELECT * FROM evolution_hypotheses WHERE id=? AND campaign=? AND client=? AND account=?",
                              (hypothesis_id, campaign_id, client, account)).fetchone()
        if row is None:
            raise HTTPException(404, "找不到该进化计划下的假设")
        return self._hypothesis_row(row)

    def list_hypotheses(self, campaign_id):
        rows = self.db.execute("SELECT * FROM evolution_hypotheses WHERE campaign=? ORDER BY generation, seq, created_at",
                               (campaign_id,)).fetchall()
        return [self._hypothesis_row(row) for row in rows]

    def save_run(self, client, account, campaign_id, hypothesis_id, metrics, status="done", gate=None):
        rid = str(uuid4())
        with self.db:
            self.db.execute(
                "INSERT INTO evolution_runs(id,campaign,hypothesis,client,account,kind,metrics,gate,status,created_at) "
                "VALUES(?,?,?,?,?,?,?,?,?,?)",
                (rid, campaign_id, hypothesis_id, client, account, "backtest",
                 json.dumps(metrics, ensure_ascii=False), json.dumps(gate, ensure_ascii=False) if gate else None,
                 status, _now_iso()))
        return rid

    def update_run_result(self, run_id, backtest_run, metrics, gate, status):
        with self.db:
            self.db.execute("UPDATE evolution_runs SET backtest_run=?, metrics=?, gate=?, status=? WHERE id=?",
                            (backtest_run, json.dumps(metrics, ensure_ascii=False),
                             json.dumps(gate, ensure_ascii=False) if gate else None, status, run_id))

    def set_run_definition(self, run_id, definition_id, revision, name):
        with self.db:
            self.db.execute("UPDATE evolution_runs SET definition_id=?, definition_revision=?, definition_name=? WHERE id=?",
                            (definition_id, revision, name, run_id))

    def link_deployment(self, run_id, definition_id, revision, name, paper_strategy_id):
        with self.db:
            self.db.execute("UPDATE evolution_runs SET definition_id=?, definition_revision=?, definition_name=?, "
                            "paper_strategy=? WHERE id=?",
                            (definition_id, revision, name, paper_strategy_id, run_id))

    def _run_row(self, row):
        return {"id": row["id"], "campaign_id": row["campaign"], "hypothesis_id": row["hypothesis"],
                "kind": row["kind"], "backtest_run_id": row["backtest_run"],
                "definition_id": row["definition_id"], "definition_revision": row["definition_revision"],
                "definition_name": row["definition_name"], "paper_strategy_id": row["paper_strategy"],
                "metrics": json.loads(row["metrics"]), "gate": json.loads(row["gate"]) if row["gate"] else None,
                "status": row["status"], "created_at": row["created_at"]}

    def list_runs(self, campaign_id):
        rows = self.db.execute("SELECT * FROM evolution_runs WHERE campaign=? ORDER BY created_at, rowid",
                               (campaign_id,)).fetchall()
        return [self._run_row(row) for row in rows]

    def save_memory(self, client, account, campaign_id, hypothesis_id, regime_tag, attribution, extra_evidence=None, note=""):
        mid = str(uuid4())
        created = _now_iso()
        expires = (now_cn() + timedelta(days=30)).isoformat()
        evidence = {**attribution["evidence"], **(extra_evidence or {})}
        with self.db:
            self.db.execute(
                "INSERT INTO evolution_memories(id,campaign,hypothesis,client,account,regime_tag,pattern_key,outcome,"
                "failure_mode,summary,note,evidence,confidence,sample_count,created_at,expires_at) "
                "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (mid, campaign_id, hypothesis_id, client, account, regime_tag, attribution["pattern_key"],
                 attribution["outcome"], attribution["failure_mode"], attribution["summary"], note[:800],
                 json.dumps(evidence, ensure_ascii=False), attribution["confidence"], attribution["sample_count"],
                 created, expires))
        return mid

    def update_memory_note(self, memory_id, note):
        with self.db:
            self.db.execute("UPDATE evolution_memories SET note=? WHERE id=?", (note[:600], memory_id))

    def list_memories(self, client, account, limit=40, campaign_id=None):
        stamp = _now_iso()
        sql = ("SELECT * FROM evolution_memories WHERE client=? AND account=? AND expires_at>? "
               + ("AND campaign=? " if campaign_id else "")
               + "ORDER BY created_at DESC LIMIT ?")
        params = (client, account, stamp, campaign_id, limit) if campaign_id else (client, account, stamp, limit)
        rows = self.db.execute(sql, params).fetchall()
        return [{"id": row["id"], "campaign_id": row["campaign"], "hypothesis_id": row["hypothesis"],
                 "regime_tag": row["regime_tag"], "pattern_key": row["pattern_key"], "outcome": row["outcome"],
                 "failure_mode": row["failure_mode"], "summary": row["summary"], "note": row["note"],
                 "evidence": json.loads(row["evidence"]), "confidence": row["confidence"],
                 "sample_count": row["sample_count"], "created_at": row["created_at"], "expires_at": row["expires_at"]}
                for row in rows]

    def memory_exists_for_pattern(self, client, account, pattern_key):
        row = self.db.execute("SELECT 1 FROM evolution_memories WHERE client=? AND account=? AND pattern_key=? LIMIT 1",
                              (client, account, pattern_key)).fetchone()
        return row is not None

    def role_overrides(self, client, account):
        rows = self.db.execute("SELECT role, reasoning_effort, use_model FROM evolution_role_settings "
                               "WHERE client=? AND account=?", (client, account)).fetchall()
        return {row["role"]: {"reasoning_effort": row["reasoning_effort"], "use_model": bool(row["use_model"])}
                for row in rows}

    def save_role_override(self, client, account, role, reasoning_effort, use_model):
        with self.db:
            self.db.execute("INSERT INTO evolution_role_settings(client,account,role,reasoning_effort,use_model) "
                            "VALUES(?,?,?,?,?) ON CONFLICT(client,account,role) DO UPDATE SET "
                            "reasoning_effort=excluded.reasoning_effort, use_model=excluded.use_model",
                            (client, account, role, reasoning_effort, int(use_model)))

    def link_trace_hypothesis(self, trace_id, hypothesis_id):
        with self.db:
            self.db.execute("UPDATE evolution_agent_traces SET hypothesis=? WHERE id=?", (hypothesis_id, trace_id))

    def save_agent_trace(self, campaign_id, client, account, role, generation, hypothesis_id, run_id, status,
                         model_info, steps, tool_calls, trace, final=None, error=None):
        tid = str(uuid4())
        with self.db:
            self.db.execute(
                "INSERT INTO evolution_agent_traces(id,campaign,client,account,role,generation,hypothesis,run_id,"
                "status,model,steps,tool_calls,trace,final,error,created_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (tid, campaign_id, client, account, role, generation, hypothesis_id, run_id, status,
                 json.dumps(model_info or {}, ensure_ascii=False), int(steps), int(tool_calls),
                 json.dumps(trace or [], ensure_ascii=False, default=str),
                 json.dumps(final, ensure_ascii=False, default=str) if final is not None else None,
                 error[:500] if error else None, _now_iso()))
        return tid

    def list_agent_trace_meta(self, campaign_id):
        rows = self.db.execute(
            "SELECT id,campaign,client,account,role,generation,hypothesis,run_id,status,model,steps,tool_calls,final,error,created_at "
            "FROM evolution_agent_traces WHERE campaign=? ORDER BY created_at, rowid", (campaign_id,)).fetchall()
        return [{"id": r["id"], "campaign_id": r["campaign"], "role": r["role"], "generation": r["generation"],
                 "hypothesis_id": r["hypothesis"], "run_id": r["run_id"], "status": r["status"],
                 "model": json.loads(r["model"] or "{}"), "steps": r["steps"], "tool_calls": r["tool_calls"],
                 "final": json.loads(r["final"]) if r["final"] else None, "error": r["error"], "created_at": r["created_at"]}
                for r in rows]

    def get_agent_trace(self, client, account, campaign_id, trace_id):
        row = self.db.execute("SELECT * FROM evolution_agent_traces WHERE id=? AND campaign=? AND client=? AND account=?",
                              (trace_id, campaign_id, client, account)).fetchone()
        if row is None:
            raise HTTPException(404, "找不到该 ReAct 轨迹")
        return {"id": row["id"], "campaign_id": row["campaign"], "role": row["role"], "generation": row["generation"],
                "hypothesis_id": row["hypothesis"], "run_id": row["run_id"], "status": row["status"],
                "model": json.loads(row["model"] or "{}"), "steps": row["steps"], "tool_calls": row["tool_calls"],
                "trace": json.loads(row["trace"] or "[]"), "final": json.loads(row["final"]) if row["final"] else None,
                "error": row["error"], "created_at": row["created_at"]}

    def reset_generation(self, campaign_id, generation):
        with self.db:
            self.db.execute("DELETE FROM evolution_memories WHERE campaign=? AND hypothesis IN "
                            "(SELECT id FROM evolution_hypotheses WHERE campaign=? AND generation=?)",
                            (campaign_id, campaign_id, generation))
            self.db.execute("DELETE FROM evolution_runs WHERE campaign=? AND hypothesis IN "
                            "(SELECT id FROM evolution_hypotheses WHERE campaign=? AND generation=?)",
                            (campaign_id, campaign_id, generation))
            self.db.execute("DELETE FROM evolution_agent_traces WHERE campaign=? AND generation=?",
                            (campaign_id, generation))
            self.db.execute("DELETE FROM evolution_hypotheses WHERE campaign=? AND generation=?",
                            (campaign_id, generation))

    def failure_distribution(self, client, account, limit=8):
        rows = self.db.execute("SELECT failure_mode, COUNT(*) AS n FROM evolution_memories WHERE client=? AND account=? "
                               "GROUP BY failure_mode ORDER BY n DESC LIMIT ?", (client, account, limit)).fetchall()
        return [{"failure_mode": r["failure_mode"], "count": r["n"]} for r in rows]

    def compact_memory_cards(self, client, account, limit=6, pattern_key=None):
        rows = self.list_memories(client, account, limit=40)
        if pattern_key:
            rows = [r for r in rows if r["pattern_key"] == pattern_key] + [r for r in rows if r["pattern_key"] != pattern_key]
        out = []
        for r in rows[:limit]:
            out.append({"failure_mode": r["failure_mode"], "pattern_key": r["pattern_key"], "outcome": r["outcome"],
                        "summary": r["summary"][:240], "note": r["note"][:200], "confidence": r["confidence"]})
        return out


def compute_candidate(frozen_input, records, spec, training, shadow):
    frozen = freeze_history(frozen_input, records)
    windows = windows_from_sessions(frozen["sessions"], training, shadow)
    result = compare(frozen)
    engine = strategy_engine(frozen)
    raw = {symbol: {row["date"]: row for row in record["raw"]} for symbol, record in frozen["instruments"].items()}
    full_signals = build_signals(frozen, raw, plan=spec["plan"])
    top_only = spec["variant"] == "top"
    rules, plan = spec["rules"], spec["plan"]

    def run_slice(days, arm_rules, arm_plan):
        sub = {**frozen, "sessions": days}
        sig = {day: full_signals[day] for day in days if day in full_signals}
        arm = replay(sub, sig, raw, top_only=top_only, engine=engine, rules=arm_rules, plan=arm_plan)
        return {"stats": arm["stats"], "sharpe": annualized_sharpe(arm["daily"], frozen["capital"]),
                "window": {"start": days[0], "end": days[-1], "sessions": len(days)}}

    train_arm = run_slice(windows["train_days"], rules, plan)
    oos_arm = run_slice(windows["oos_days"], rules, plan)
    shadow_arm = run_slice(windows["shadow_days"], rules, plan)

    slip = min(9000, max(rules["slippage_bps"] + 10, rules["slippage_bps"] * 2))
    s_rules, _ = scenario_rules(spec, {"slippage_bps": slip})
    c_rules, _ = scenario_rules(spec, {"commission_multiple": 2})
    stress_rules = execution_rules({**s_rules, "buy_bps": c_rules["buy_bps"], "sell_bps": c_rules["sell_bps"],
                                    "minimum_commission": c_rules["minimum_commission"]})
    stress_arm = run_slice(windows["oos_days"], stress_rules, plan)

    grid_levels = _grid_levels(rules["hold_sessions"])
    rob_cfg = robustness_config({"variant": spec["variant"],
                                 "training_sessions": len(windows["train_days"]),
                                 "test_sessions": len(windows["oos_days"]),
                                 "grid": {"hold_sessions": grid_levels}, "objective": "pnl", "min_trades": 0},
                                spec, has_validation=True)
    grid_report = run_grid(frozen, {**result, "id": "pending"}, rob_cfg,
                           replay_module={"build_signals": lambda _h, _raw: full_signals, "replay": replay})
    grid_rows = grid_report["grid"]
    positive_ratio = round(sum(1 for row in grid_rows if row["stats"]["return_pct"] > 0) / len(grid_rows), 4) if grid_rows else 0.0
    variant_full = next(arm for arm in result["variants"] if arm["id"] == spec["variant"])
    metrics = {
        "windows": {"train": train_arm["window"], "validation": oos_arm["window"], "shadow": shadow_arm["window"]},
        "train": train_arm, "oos": oos_arm, "shadow": shadow_arm,
        "stress": {"return_pct": stress_arm["stats"]["return_pct"], "slippage_bps": slip,
                   "window": stress_arm["window"]},
        "robust": {"positive_train_ratio": positive_ratio, "scenario_count": len(grid_rows),
                   "levels": grid_levels, "grid_selected": grid_report.get("selected"),
                   "grid_test_return_pct": grid_report["test_stats"]["return_pct"]},
        "full": {"return_pct": variant_full["stats"]["return_pct"], "drawdown_pct": variant_full["stats"]["drawdown_pct"],
                 "sells": variant_full["stats"]["sells"], "window": {"start": frozen["start"], "end": frozen["end"],
                                                                   "sessions": len(frozen["sessions"])}},
        "benchmark_oos_pct": benchmark_return(frozen["benchmark"], windows["oos_days"]),
        "benchmark_full_pct": result["benchmark_pct"],
        "engine": result["engine"], "input_hash": result["input_hash"],
        "source": frozen["source"], "coverage": frozen["coverage"],
    }
    return frozen, result, metrics


def _grid_levels(base):
    low, high = 1, 60
    center = int(base)
    values = {max(low, min(high, center + offset)) for offset in (-2, -1, 0, 2)}
    while len(values) < 3:
        values.add(min(high, max(low, center + len(values) + 3)))
    return sorted(values)[:4]


def windows_from_sessions(sessions, training, shadow):
    n = len(sessions)
    if training < 20 or shadow < 5 or n < training + 10 + shadow:
        raise EvolutionValidation(f"回测交易日共 {n} 天，至少需要 训练窗({training}) + 10 + 影子留出窗({shadow}) 个交易日")
    return {"train_days": sessions[:training],
            "oos_days": sessions[training:n - shadow],
            "shadow_days": sessions[n - shadow:]}


def default_window(calendar, now):
    cursor = now.date()
    if now.time() < CLOSE and calendar.is_open(cursor):
        cursor -= timedelta(days=1)
    end = None
    days = []
    while cursor >= now.date() - timedelta(days=600):
        if calendar.is_open(cursor):
            if end is None:
                end = cursor
            days.append(cursor)
            if len(days) >= 180:
                break
        cursor -= timedelta(days=1)
    if end is None or len(days) < 180:
        raise EvolutionValidation("本地交易日历数据不足，请显式指定回测起止日期")
    return str(days[-1]), str(end)





def _extract_bars_for_regime(app, camp):
    warehouse = getattr(app.state, "warehouse", None)
    if camp.get("dataset"):
        raw = camp["dataset"].get("data", {}).get(BENCHMARK, {}).get("raw", [])
        regime = regime_from_bars(raw, "随回测输入冻结的深证 A 指样本")
        if regime["tag"] != "unknown":
            return regime
    if warehouse is not None:
        try:
            start = str(parse_date(camp["start"]) - timedelta(days=120))
            rows = warehouse.rows(BENCHMARK, "raw", parse_date(start), parse_date(camp["end"]))
            bars = [{"date": str(row.get("time", row.get("date", "")))[:10], "close": row.get("close")} for row in rows]
            return regime_from_bars(bars, "本地行情仓库 · 深证 A 指（tencent）")
        except Exception:
            pass
    return {"tag": "unknown", "label": "基准样本不足", "as_of": None, "benchmark": BENCHMARK, "source": "无可用基准序列"}


def model_config_for(request):
    try:
        prefs = research_preferences(request)
        config = prefs.model_settings.current()
        return config if config and config.model else None
    except (HTTPException, AttributeError):
        return None


def roles_public(request, client, account, store):
    overrides = store.role_overrides(client, account)
    config = model_config_for(request)
    result = []
    for role in ROLE_CATALOG:
        override = overrides.get(role["id"], {})
        effort = override.get("reasoning_effort", role["default_effort"])
        active = config is not None
        result.append({**role, "use_model": True, "reasoning_effort": effort,
                       "effective_mode": "react_ai" if active else "model_required",
                       "model": {"provider": config.provider, "model": config.model} if active else None})
    return result


class EvolutionEngine:
    def __init__(self, db):
        self.db = db
        self.store = EvolutionStore(db)
        self.tasks = {}
        self._datasets = {}
        self._regimes = {}

    def detail(self, request, client, account, campaign_id, with_live=True):
        campaign = self.store.get_campaign(client, account, campaign_id)
        hypotheses = self.store.list_hypotheses(campaign_id)
        runs = self.store.list_runs(campaign_id)
        run_by_hyp = {}
        for run in runs:
            run_by_hyp.setdefault(run["hypothesis_id"], []).append(run)
        hyps_out = []
        for hyp in hypotheses:
            hruns = run_by_hyp.get(hyp["id"], [])
            latest = hruns[-1] if hruns else None
            item = dict(hyp)
            item["is_champion"] = campaign["champion_id"] == hyp["id"]
            item["run"] = latest
            item["backtest_run_id"] = latest["backtest_run_id"] if latest else None
            item["paper_strategy_id"] = latest["paper_strategy_id"] if latest else None
            item["definition_ref"] = ({"id": latest["definition_id"], "revision": latest["definition_revision"],
                                       "name": latest["definition_name"]}
                                      if latest and latest["definition_id"] and latest["definition_revision"] else None)
            hyps_out.append(item)
        edges = [{"from": h["parent_id"], "to": h["id"]} for h in hyps_out if h["parent_id"]]
        live_paper = {}
        if with_live:
            try:
                live_paper = self.live_paper_snapshots(request.app, client, account, campaign_id)
            except Exception:
                live_paper = {}
        summary_counts = {"total": len(hyps_out),
                          "gate_passed": sum(1 for h in hyps_out if h["status"] == "gate_passed"),
                          "deployed": sum(1 for h in hyps_out if h["paper_strategy_id"]),
                          "critic_rejected": sum(1 for h in hyps_out if h["status"] == "critic_rejected"),
                          "failed": sum(1 for h in hyps_out if h["status"] in ("gate_failed", "error"))}
        return {"campaign": campaign, "hypotheses": hyps_out, "runs": runs,
                "memories": self.store.list_memories(client, account, limit=20, campaign_id=campaign_id),
                "traces": self.store.list_agent_trace_meta(campaign_id),
                "edges": edges, "live_paper": live_paper, "summary_counts": summary_counts,
                "roles": roles_public(request, client, account, self.store)}

    def create_campaign(self, request, client, account, body):
        calendar = request.app.state.station_history.calendar
        now = now_cn()
        if "start" not in body or "end" not in body:
            default_start, default_end = default_window(calendar, now)
            start_raw, end_raw = body.get("start", default_start), body.get("end", default_end)
        else:
            start_raw, end_raw = body["start"], body["end"]
        goal = _clean_text(body.get("goal"), "在样本外、稳健性与成本压力约束下改进模拟策略表现", 200)
        try:
            input_symbols, names_map = resolve_tokens(self.db, body.get("symbols"))
            syms = symbols_for(input_symbols)
            catalog_names = names_for_symbols(self.db, syms)
            names_map = {sym: names_map.get(sym) or catalog_names.get(sym, sym) for sym in syms}
            parse_gate_config(body.get("gate"))
            cfg_raw = body.get("config") or {}
            if not isinstance(cfg_raw, dict) or cfg_raw.keys() - {*CAMPAIGN_DEFAULTS, "gate"}:
                raise EvolutionValidation("进化预算或配置包含未知字段")
            max_gens = cfg_raw.get("max_generations", CAMPAIGN_DEFAULTS["max_generations"])
            per_gen = cfg_raw.get("per_generation", CAMPAIGN_DEFAULTS["per_generation"])
            training = cfg_raw.get("training_sessions", CAMPAIGN_DEFAULTS["training_sessions"])
            shadow = cfg_raw.get("shadow_sessions", CAMPAIGN_DEFAULTS["shadow_sessions"])
            capital = cfg_raw.get("capital", CAMPAIGN_DEFAULTS["capital"])
            auto_deploy = cfg_raw.get("auto_deploy", CAMPAIGN_DEFAULTS["auto_deploy"])
            for label, value, low, high in (("max_generations", max_gens, 1, 10),
                                            ("per_generation", per_gen, 1, 4),
                                            ("training_sessions", training, 20, 200),
                                            ("shadow_sessions", shadow, 5, 60)):
                if type(value) is not int or not low <= value <= high:
                    raise EvolutionValidation(f"{label} 须为 {low} 至 {high} 的整数")
            if type(capital) not in (int, float) or not 100 <= capital <= 10_000_000:
                raise EvolutionValidation("起始资金须在 100 至 10,000,000 元之间")
            if type(auto_deploy) is not bool:
                raise EvolutionValidation("auto_deploy 须为布尔值")
            first, last = parse_date(start_raw), parse_date(end_raw)
            if (last - first).days < 30 or (last - first).days > 365:
                raise EvolutionValidation("回测区间须在 30 至 365 个自然日之间")
            dataset = body.get("dataset")
            if dataset is not None and (not isinstance(dataset, dict) or not isinstance(dataset.get("data"), dict)):
                raise EvolutionValidation("行情数据文件结构无效")
            draft_spec = strategy_spec({})
            draft_def = {"id": str(uuid4()), "revision": 1, "name": "进化校验", "spec": draft_spec, "source": None}
            bt_body = {"start": start_raw, "end": end_raw, "symbols": syms, "capital": str(int(capital)),
                       "label": "进化参数校验", "dataset": dataset}
            spec_input, _ = backtest_input(bt_body, calendar, now,
                                           getattr(getattr(request.app.state, "catalog_sync", None), "store", None),
                                           definition=draft_def)
            windows_from_sessions(spec_input["sessions"], training, shadow)
            config = {"max_generations": max_gens, "per_generation": per_gen, "training_sessions": training,
                      "shadow_sessions": shadow, "auto_deploy": auto_deploy,
                      "gate": parse_gate_config(body.get("gate") or (cfg_raw.get("gate") if isinstance(cfg_raw, dict) else None)),
                      "seed": uuid4().hex[:12]}
        except (ValueError, EvolutionValidation) as exc:
            raise HTTPException(422, str(exc)) from exc
        stored_body = {"goal": goal, "symbols": syms, "names": names_map, "start": str(first), "end": str(last),
                       "capital": int(capital), "config": config}
        return self.store.create_campaign(client, account, stored_body, dataset)

    async def start(self, app, client, account, campaign_id, wait=False):
        camp = self.store.get_campaign(client, account, campaign_id)
        task = self.tasks.get(campaign_id)
        if task is None or task.done():
            if camp["status"] == "completed":
                return
            self.store.update_campaign(campaign_id, status="running", error=None)
            task = asyncio.create_task(self._run(app, client, account, campaign_id))
            self.tasks[campaign_id] = task

            def _cleanup(done_task):
                self.tasks.pop(campaign_id, None)
                if not done_task.cancelled():
                    done_task.exception()

            task.add_done_callback(_cleanup)
        if wait:
            await asyncio.shield(task)

    def pause(self, client, account, campaign_id):
        camp = self.store.get_campaign(client, account, campaign_id)
        if camp["status"] in ("running", "pause_requested"):
            self.store.update_campaign(campaign_id, status="pause_requested")

    def _paused(self, campaign_id):
        if self.store.campaign_status(campaign_id) == "pause_requested":
            self.store.update_campaign(campaign_id, status="paused", stage=self._current_stage(campaign_id))
            return True
        return False

    def _current_stage(self, campaign_id):
        row = self.db.execute("SELECT stage FROM evolution_campaigns WHERE id=?", (campaign_id,)).fetchone()
        return row["stage"] if row else "paused"

    async def _run(self, app, client, account, campaign_id):
        store = self.store
        try:
            camp = store.internal_campaign(campaign_id)
            config = camp["config"]
            gate_cfg = config["gate"]
            roles = self._role_states(app, client, account)
            if roles["alpha"]["model_config"] is None:
                raise ReactAgentError("未配置可用的大模型：全部角色均为 AI 驱动 ReAct，请在设置→模型中配置可用模型后重试")
            self._datasets[campaign_id] = camp.get("dataset")
            regime = _extract_bars_for_regime(app, camp)
            self._regimes[campaign_id] = regime

            while camp["completed_generations"] < config["max_generations"]:
                if self._paused(campaign_id):
                    return
                generation = camp["completed_generations"] + 1
                existing = [h for h in store.list_hypotheses(campaign_id) if h["generation"] == generation]
                if existing:
                    store.reset_generation(campaign_id, generation)

                store.update_campaign(campaign_id, stage="cio")
                cio_brief = await self._run_cio_react(app, client, account, campaign_id, generation, camp, regime, roles["cio"])
                if self._paused(campaign_id):
                    return

                store.update_campaign(campaign_id, stage="alpha")
                created_count = await self._propose_generation(app, client, account, camp, generation, regime, roles, cio_brief)
                if created_count == 0:
                    raise ReactAgentError("本代 Alpha ReAct 未产出任何通过校验的假设，已停止且未使用启发式替代")

                all_hyps = store.list_hypotheses(campaign_id)
                batch = [h for h in all_hyps if h["generation"] == generation]
                store.update_campaign(campaign_id, stage="critic")
                await self._review_batch(client, account, campaign_id, generation, batch, roles["critic"])

                store.update_campaign(campaign_id, stage="validation")
                validated_ok = 0
                ai_errors = 0
                non_rejected = 0
                for hyp in batch:
                    fresh = store.get_hypothesis(client, account, campaign_id, hyp["id"])
                    if fresh["status"] in TERMINAL_HYPOTHESIS_STATUSES:
                        if fresh["status"] == "ai_error":
                            ai_errors += 1
                        continue
                    non_rejected += 1
                    if self._paused(campaign_id):
                        return
                    outcome = await self._validate_one(app, client, account, camp, fresh, gate_cfg, roles)
                    if outcome == "ai_error":
                        ai_errors += 1
                    else:
                        validated_ok += 1
                    if self._paused(campaign_id):
                        return
                if non_rejected > 0 and validated_ok == 0 and ai_errors > 0:
                    raise ReactAgentError("本代候选全部因 AI 模型调用失败而未完成验证，已停止且未回退为代码模拟")

                store.update_campaign(campaign_id, completed_generations=generation, stage="attribution")
                camp = store.get_campaign(client, account, campaign_id)
                if config["auto_deploy"] and camp.get("champion_id"):
                    try:
                        await self.promote(app, client, account, campaign_id, camp["champion_id"])
                    except HTTPException:
                        pass

            final = self.store.get_campaign(client, account, campaign_id)
            hyps = self.store.list_hypotheses(campaign_id)
            passed = sum(1 for h in hyps if h["status"] == "gate_passed")
            deployed = sum(1 for r in self.store.list_runs(campaign_id) if r["paper_strategy_id"])
            base_summary = (f"完成 {final['completed_generations']} 代进化，累计 {len(hyps)} 个假设："
                            f"{passed} 个通过全部硬门控、{deployed} 个已部署模拟策略；"
                            f"{'当前存在冠军候选' if final.get('champion_id') else '本轮未产生通过全部门控的冠军'}。")
            ai_review = await self._run_cio_final_review(app, client, account, campaign_id, final, hyps, roles["cio"])
            summary = base_summary + (f" CIO 总评：{ai_review}" if ai_review else "")
            store.update_campaign(campaign_id, status="completed", stage="done", summary=summary,
                                  finished_at=_now_iso())
            try:
                await self.record_paper_memories(app, client, account, campaign_id)
            except Exception:
                pass
        except ReactAgentError as exc:
            store.update_campaign(campaign_id, status="failed", stage="ai_error", error=str(exc)[:300], finished_at=_now_iso())
        except asyncio.CancelledError:
            store.update_campaign(campaign_id, status="paused", finished_at=None)
            raise
        except Exception as exc:
            store.update_campaign(campaign_id, status="failed", error=str(exc)[:300], finished_at=_now_iso())

    def _role_states(self, app, client, account):
        overrides = self.store.role_overrides(client, account)
        config = None
        try:
            if client.startswith("user:"):
                config = app.state.user_research(client.split(":", 1)[1]).model_settings.current()
            else:
                config = app.state.local_research.model_settings.current()
            if config and (not config.model or not config.base_url):
                config = None
        except (AttributeError, KeyError):
            config = None
        states = {}
        for role in ROLE_CATALOG:
            override = overrides.get(role["id"], {})
            effort = override.get("reasoning_effort", role["default_effort"]) or role["default_effort"]
            states[role["id"]] = {"effort": effort, "model_config": config}
        return states

    async def _invoke_react(self, client, account, campaign_id, generation, role, hypothesis_id, run_id, *,
                            instructions, task, tools, final_schema, effort, model_config,
                            max_steps=10, timeout_seconds=360.0, validate_final=None):
        store = self.store
        try:
            result = await run_react_agent(
                role_name=role, instructions=instructions, task=task, tools=tools, final_schema=final_schema,
                model_config=model_config, reasoning_effort=effort, max_steps=max_steps,
                timeout_seconds=timeout_seconds, validate_final=validate_final)
        except ReactAgentError as exc:
            m_info = {"provider": model_config.provider if model_config else None,
                      "model": model_config.model if model_config else None}
            trace_list = exc.trace or []
            store.save_agent_trace(
                campaign_id, client, account, role, generation, hypothesis_id, run_id, "error", m_info,
                len(trace_list), sum(1 for t in trace_list if t.get("kind") == "tool_call"), trace_list,
                error=str(exc)[:400])
            raise
        trace_id = store.save_agent_trace(
            campaign_id, client, account, role, generation, hypothesis_id, run_id, "done",
            result["model"], result["steps"], result["tool_calls"], result["trace"], final=result["final"])
        return result, trace_id

    async def _run_cio_react(self, app, client, account, campaign_id, generation, camp, regime, state):
        store = self.store
        champion_info = None
        if camp.get("champion_id"):
            try:
                ch = store.get_hypothesis(client, account, campaign_id, camp["champion_id"])
                champion_info = {"generation": ch["generation"], "seq": ch["seq"], "template": ch["template"], "spec": ch["spec"]}
            except HTTPException:
                champion_info = None

        def progress_tool(_args):
            hyps = store.list_hypotheses(campaign_id)
            return {"completed_generations": camp["completed_generations"], "max_generations": camp["config"]["max_generations"],
                    "total_hypotheses_so_far": len(hyps), "champion": champion_info}

        tools = [
            ReactTool("get_market_regime", "读取本地基准计算的市场 Regime 标签与依据", {"type": "object", "properties": {}},
                      lambda args: self._regimes.get(campaign_id, regime)),
            ReactTool("get_campaign_progress", "读取当前计划进度与现任冠军参数", {"type": "object", "properties": {}}, progress_tool),
            ReactTool("get_failure_distribution", "读取本机历史经验记忆中的失败模式分布与近期教训",
                      {"type": "object", "properties": {}},
                      lambda args: {"by_mode": store.failure_distribution(client, account),
                                    "lessons": store.compact_memory_cards(client, account, limit=6)}),
            ReactTool("get_template_catalog", "读取可用的 L1 策略模板说明与边界", {"type": "object", "properties": {}},
                      lambda args: {t: {"label": info["label"], "description": info["description"]}
                                    for t, info in strategy_catalog().items()}),
        ]
        schema = {"type": "object", "required": ["focus_brief", "risk_stance", "preferred_templates"],
                  "properties": {"focus_brief": {"type": "string"},
                                 "risk_stance": {"type": "string", "enum": ["conservative", "balanced", "aggressive"]},
                                 "preferred_templates": {"type": "array", "items": {"type": "string", "enum": list(TEMPLATES)}}},
                  "additionalProperties": False}
        instructions = (
            "你是 CIO 总调度（AI 驱动 ReAct 智能体）。先用工具读取市场 Regime、历史失败记忆与计划进度，"
            "再决定这一代研究员应优先探索的模板方向与风险取向（conservative/balanced/aggressive）。"
            "focus_brief 用 150 字以内中文写出给研究团队的具体研究方向；所有建议只针对模拟研究，不下真实交易指令。"
        )
        task = {"goal": camp["goal"], "generation": generation, "symbols": camp["symbols"],
                "universe_names": camp.get("names") or {}}
        result, _tid = await self._invoke_react(
            client, account, campaign_id, generation, "cio", None, None,
            instructions=instructions, task=task, tools=tools, final_schema=schema,
            effort=state["effort"], model_config=state["model_config"], max_steps=7, timeout_seconds=180,
            validate_final=lambda f: None if f["focus_brief"].strip() else "focus_brief 不能为空")
        return result["final"]

    async def _run_cio_final_review(self, app, client, account, campaign_id, camp, hyps, state):
        if state["model_config"] is None:
            return ""
        tool = ReactTool("get_generation_outcomes", "读取每代假设通过门控与淘汰分布", {"type": "object", "properties": {}},
                         lambda args: [{"generation": h["generation"], "status": h["status"], "template": h["template"]} for h in hyps])
        schema = {"type": "object", "required": ["overall_assessment"], "properties": {"overall_assessment": {"type": "string"}},
                  "additionalProperties": False}
        try:
            result, _tid = await self._invoke_react(
                client, account, campaign_id, max(1, camp["completed_generations"]), "cio", None, None,
                instructions="你是 CIO 总调度（AI ReAct）。先调用工具查看各代结果，"
                            "再用 120 字以内中文给出整体复盘评语（只做模拟研究评价）。",
                task={"goal": camp["goal"]}, tools=[tool], final_schema=schema,
                effort=state["effort"], model_config=state["model_config"], max_steps=4, timeout_seconds=120)
            return result["final"]["overall_assessment"][:240]
        except ReactAgentError:
            return ""

    async def _propose_generation(self, app, client, account, camp, generation, regime, roles, cio_brief):
        store = self.store
        cid = camp["id"]
        config = camp["config"]
        all_hyps = store.list_hypotheses(cid)
        parent_hyp = store.get_hypothesis(client, account, cid, camp["champion_id"]) if camp.get("champion_id") else None
        if parent_hyp is None and generation > 1:
            best_scores = {r["hypothesis_id"]: r["gate"]["score"] for r in store.list_runs(cid)
                           if r["gate"] and isinstance(r["gate"].get("score"), (int, float))}
            prior = [h for h in all_hyps if h["generation"] < generation]
            scored = [h for h in prior if h["id"] in best_scores]
            parent_hyp = max(scored, key=lambda h: best_scores[h["id"]]) if scored else (prior[-1] if prior else None)
        parent_spec = parent_hyp["spec"] if parent_hyp else None

        prior_runs = store.list_runs(cid)
        gate_by_hyp = {r["hypothesis_id"]: r["gate"] for r in prior_runs if r["gate"]}
        prior_compact = []
        for h in all_hyps[-12:]:
            g = gate_by_hyp.get(h["id"]) or {}
            prior_compact.append({"generation": h["generation"], "seq": h["seq"], "template": h["template"],
                                  "status": h["status"], "spec": h["spec"],
                                  "gate_passed": g.get("passed"), "gate_reasons": (g.get("reasons") or [])[:2]})

        schema = {"type": "object", "required": ["thesis", "falsification", "spec", "mutation_note"],
                  "properties": {"thesis": {"type": "string"}, "falsification": {"type": "string"},
                                 "spec": {"type": "object"}, "mutation_note": {"type": "string"}},
                  "additionalProperties": False}
        angles = ["趋势突破与动量延续", "均值回归与超跌反弹", "量价确认与参数微调", "低换手与成本约束"]
        instructions = (
            "你是 Alpha 研究员（AI 驱动 ReAct 智能体）。你不能凭空编造回测数据，必须先用工具了解市场 Regime、历史经验、"
            "上轮门控结果，再用 validate_candidate_spec 校验你最终采用的 spec 参数合法后再输出 final。\n"
            "规则：只允许 L1 范围——template 在 breakout/ma_cross/rsi_reversion/boll_reversion 内；"
            "parameters 在工具返回的模板参数范围内；rules 中只建议 position_pct(5~30), positions(2~8), reserve_pct(20~70), "
            "hold_sessions(2~40), open_protection_pct(5~15) 的整数；plan.criteria 可用 breakout('close'/'confirmed')、"
            "min_rvol(0~8 数字)、min_excess_5(-10~20 数字)；variant 用 'top' 或 'all'；entry_day 默认 'daily'。\n"
            "输出 thesis（中文假设与机制，120字内）、falsification（中文证伪条件，100字内）、spec（完整合法 spec 对象）、"
            "mutation_note（相对父代或基线的改动理由，80字内）。"
        )

        async def propose_one(seq):
            state = roles["alpha"]
            validated_fps = set()

            def validate_tool(args):
                candidate = args.get("candidate")
                try:
                    if not isinstance(candidate, dict):
                        raise ValueError("candidate 须为对象")
                    raw = {"strategy": candidate.get("strategy"), "plan": candidate.get("plan", DEFAULT_PLAN),
                           "rules": candidate.get("rules", RULES), "variant": candidate.get("variant", "top"),
                           "entry_day": candidate.get("entry_day", "daily"), "require_complete_ranking": False}
                    norm = strategy_spec(raw)
                    validated_fps.add(fingerprint(norm))
                    return {"valid": True, "normalized_spec": norm}
                except (ValueError, TypeError, KeyError) as exc:
                    return {"valid": False, "error": str(exc)}

            tools = [
                ReactTool("get_market_regime", "读取市场 Regime 标签、20 日收益与波动率", {"type": "object", "properties": {}},
                          lambda args: self._regimes.get(cid, regime)),
                ReactTool("get_experience_memories", "检索历史归因经验卡（成功与失败教训）",
                          {"type": "object", "properties": {"limit": {"type": "integer", "minimum": 1, "maximum": 12}}},
                          lambda args: store.compact_memory_cards(client, account, int(args.get("limit", 6)))),
                ReactTool("get_prior_hypotheses", "读取本计划此前假设的参数与门控结果",
                          {"type": "object", "properties": {"limit": {"type": "integer", "minimum": 1, "maximum": 12}}},
                          lambda args: prior_compact[-int(args.get("limit", 8)):]),
                ReactTool("get_template_parameters", "查询各 L1 模板可接受参数的 min/max/default", {"type": "object", "properties": {}},
                          lambda args: {t: info["parameters"] for t, info in strategy_catalog().items()}),
                ReactTool("validate_candidate_spec", "校验候选 spec 是否满足策略模板与规则边界；只有 valid=True 的才能用于 final",
                          {"type": "object", "required": ["candidate"], "properties": {"candidate": {"type": "object"}}},
                          validate_tool),
            ]
            task = {"goal": camp["goal"], "universe_names": camp.get("names") or {}, "regime": regime,
                    "generation": generation, "exploration_angle": angles[(seq - 1) % len(angles)],
                    "parent_spec": parent_spec, "cio_focus": cio_brief}

            def check_final(final):
                try:
                    norm = strategy_spec(final["spec"])
                except ValueError as exc:
                    return f"spec 未通过 strategy_spec 边界校验：{exc}，请调用 validate_candidate_spec 修正"
                if fingerprint(norm) not in validated_fps:
                    return "final.spec 尚未通过 validate_candidate_spec 工具校验；请把最终 spec 传给该工具确认 valid=True 后再输出"
                if not final["thesis"].strip() or not final["falsification"].strip():
                    return "thesis 与 falsification 不能为空"
                return None

            result, trace_id = await self._invoke_react(
                client, account, cid, generation, "alpha", None, None,
                instructions=instructions, task=task, tools=tools, final_schema=schema,
                effort=state["effort"], model_config=state["model_config"],
                max_steps=10, timeout_seconds=300, validate_final=check_final)
            final = result["final"]
            spec = strategy_spec(final["spec"])
            chosen = {"spec": spec, "thesis": final["thesis"][:300], "falsification": final["falsification"][:300],
                      "generator": "react_ai",
                      "model": {"provider": result["model"]["provider"], "model": result["model"]["model"],
                                "react_steps": result["steps"], "tool_calls": result["tool_calls"],
                                "mutation_note": final["mutation_note"][:200]}}
            return chosen, trace_id

        raw_results = await asyncio.gather(*(propose_one(seq) for seq in range(1, config["per_generation"] + 1)),
                                           return_exceptions=True)
        seen_fps = set()
        saved = 0
        for seq, item in enumerate(raw_results, 1):
            if isinstance(item, BaseException):
                continue
            chosen, trace_id = item
            fp = fingerprint(chosen["spec"])
            if fp in seen_fps:
                continue
            seen_fps.add(fp)
            chosen["parent_id"] = parent_hyp["id"] if parent_hyp else None
            chosen["regime"] = regime
            hid = store.save_hypothesis(client, account, cid, generation, seq, chosen)
            store.link_trace_hypothesis(trace_id, hid)
            saved += 1
        return saved

    async def _review_batch(self, client, account, campaign_id, generation, batch, critic_state):
        store = self.store
        proposed = [h for h in batch if h["status"] == "proposed"]
        if not proposed:
            return
        schema = {"type": "object", "required": ["verdict", "reasons", "risks"],
                  "properties": {"verdict": {"type": "string", "enum": ["pass", "reject"]},
                                 "reasons": {"type": "array", "items": {"type": "string"}, "minItems": 1},
                                 "risks": {"type": "array", "items": {"type": "string"}}},
                  "additionalProperties": False}
        instructions = (
            "你是独立红队审查官（AI 驱动 ReAct 智能体）。候选回测尚未运行，你看不到本轮结果，也不得替研究员辩护。"
            "必须先调用工具检查规则风险、参数边界与计划内重复情况，再独立给出 verdict（pass 或 reject）、reasons（至少一条中文理由）"
            "和 risks（风险点列表）。只输出 final JSON。"
        )

        async def review_one(hyp):
            spec = hyp["spec"]
            fp = hyp["fingerprint"]
            priors = [h for h in store.list_hypotheses(campaign_id) if h["id"] != hyp["id"] and h["fingerprint"] == fp]

            def dup_tool(_args):
                return {"fingerprint": fp, "duplicate_count": len(priors),
                        "duplicates": [{"generation": h["generation"], "seq": h["seq"], "status": h["status"]} for h in priors[:5]]}

            def rule_tool(_args):
                base = _rule_critic(spec, fp, set())
                rules = spec["rules"]
                return {"warnings": base["warnings"], "extreme_flags": base["veto_reasons"],
                        "position_pct": rules["position_pct"], "positions": rules["positions"],
                        "reserve_pct": rules["reserve_pct"], "position_times_count_pct": rules["position_pct"] * rules["positions"]}

            tools = [
                ReactTool("inspect_candidate_rules", "读取该候选的模板、参数与规则诊断提示",
                          {"type": "object", "properties": {}}, rule_tool),
                ReactTool("check_duplicate_in_campaign", "检查该参数组合是否已在本计划历史中被检验过",
                          {"type": "object", "properties": {}}, dup_tool),
                ReactTool("get_similar_experience", "检索与该候选同模板或相似规则的历史失败经验",
                          {"type": "object", "properties": {"limit": {"type": "integer", "minimum": 1, "maximum": 10}}},
                          lambda args: store.compact_memory_cards(
                              client, account, int(args.get("limit", 5)),
                              pattern_key=f"{hyp['template']}:{spec.get('variant', 'top')}")),
            ]
            result, _tid = await self._invoke_react(
                client, account, campaign_id, generation, "critic", hyp["id"], None,
                instructions=instructions, task={"thesis": hyp["thesis"], "falsification": hyp["falsification"],
                                                "spec": spec, "mutation_note": (hyp.get("model") or {}).get("mutation_note")},
                tools=tools, final_schema=schema, effort=critic_state["effort"], model_config=critic_state["model_config"],
                max_steps=8, timeout_seconds=240,
                validate_final=lambda f: None if f["reasons"] and all(r.strip() for r in f["reasons"]) else "reasons 至少一条非空")
            final = result["final"]
            server_vetoes = [f"代码护栏：参数组合与历史已测记录完全重复（{len(priors)} 次）"] if priors else []
            ai_verdict = final["verdict"]
            veto_reasons = (final["reasons"] if ai_verdict == "reject" else []) + server_vetoes
            verdict = "reject" if veto_reasons else "pass"
            return {"verdict": verdict, "ai_verdict": ai_verdict, "reasons": final["reasons"], "risks": final["risks"],
                    "veto_reasons": veto_reasons, "warnings": [], "server_vetoes": server_vetoes,
                    "mode": "react_ai", "model_review": {"status": "done", "verdict": ai_verdict, "reasons": final["reasons"]}}

        results = await asyncio.gather(*(review_one(h) for h in proposed), return_exceptions=True)
        for hyp, item in zip(proposed, results):
            if isinstance(item, BaseException):
                store.update_hypothesis(hyp["id"], critic={"verdict": "ai_error", "mode": "react_ai",
                                                           "error": str(item)[:200], "veto_reasons": []}, status="ai_error")
            else:
                store.update_hypothesis(hyp["id"], critic=item,
                                        status="critic_rejected" if item["verdict"] == "reject" else "proposed")

    async def _validate_one(self, app, client, account, camp, hyp, gate_cfg, roles):
        store = self.store
        cid = camp["id"]
        config = camp["config"]
        run_id = store.save_run(client, account, cid, hyp["id"], {}, status="running")
        store.update_hypothesis(hyp["id"], status="validating")
        def_name = f"进化 G{hyp['generation']} · {TEMPLATE_LABELS[hyp['template']]} #{hyp['seq']}"
        definition_id = str(uuid4())
        state_cache = {"done": False, "lock": asyncio.Lock(), "gate": None, "gate_tool_called": False, "engine_error": None}
        state = roles["validator"]

        async def ensure_computed():
            if state_cache["done"] or state_cache.get("engine_error"):
                return
            async with state_cache["lock"]:
                if state_cache["done"] or state_cache.get("engine_error"):
                    return
                try:
                    calendar = app.state.station_history.calendar
                    now = now_cn()
                    spec_def = {"id": definition_id, "revision": 1, "name": def_name, "spec": hyp["spec"], "source": None}
                    dataset = self._datasets.get(cid)
                    body = {"start": camp["start"], "end": camp["end"], "symbols": camp["symbols"],
                            "capital": str(camp["capital"]), "label": def_name, "require_complete_ranking": False}
                    if dataset is not None:
                        body["dataset"] = dataset
                    catalog_store = getattr(getattr(app.state, "catalog_sync", None), "store", None)
                    frozen_input, records = backtest_input(body, calendar, now, catalog_store, definition=spec_def)
                    name_lookup = camp.get("names") or {}
                    frozen_input["names"] = {sym: name_lookup.get(sym, label) for sym, label in frozen_input["names"].items()}
                    if records is None:
                        records = await fill_warehouse_gaps(getattr(app.state, "warehouse", None),
                                                            getattr(app.state, "market_research", None), frozen_input)
                    frozen, result, metrics = await run_in_threadpool(
                        compute_candidate, frozen_input, records, hyp["spec"], config["training_sessions"],
                        config["shadow_sessions"])
                    saved = app.state.portfolio_runs.save(client, account, frozen, result)
                    metrics["robust"]["run_id"] = saved["id"]
                    metrics["definition_id"] = definition_id
                    metrics["definition_revision"] = 1
                    metrics["definition_name"] = def_name
                    self._regimes[cid] = regime_from_bars(frozen["benchmark"], frozen.get("source", "本地行情快照"))
                    state_cache.update(done=True, frozen=frozen, result=result, saved=saved, metrics=metrics)
                except Exception as exc:
                    from fastapi import HTTPException as FastHTTPError
                    msg = exc.detail if isinstance(exc, FastHTTPError) and isinstance(exc.detail, str) else str(exc)
                    msg = (msg or type(exc).__name__)[:300]
                    state_cache["engine_error"] = msg
                    state_cache["metrics"] = {"error": msg, "windows": {"requested": {"start": camp["start"], "end": camp["end"]}}}

        async def backtest_tool(_args):
            await ensure_computed()
            if state_cache.get("engine_error"):
                return {"ok": False, "error": state_cache["engine_error"]}
            m = state_cache["metrics"]
            return {"ok": True, "backtest_run_id": state_cache["saved"]["id"], "full": m["full"], "oos": m["oos"],
                    "windows": m["windows"], "benchmark_oos_pct": m["benchmark_oos_pct"], "source": m["source"]}

        async def robust_tool(_args):
            await ensure_computed()
            if state_cache.get("engine_error"):
                return {"ok": False, "error": state_cache["engine_error"]}
            m = state_cache["metrics"]
            sel = m["robust"].get("grid_selected") or {}
            return {"ok": True, "positive_train_ratio": m["robust"]["positive_train_ratio"],
                    "scenario_count": m["robust"]["scenario_count"], "levels": m["robust"]["levels"],
                    "grid_best_change": sel.get("change"), "grid_test_return_pct": m["robust"]["grid_test_return_pct"]}

        async def stress_holdout_tool(_args):
            await ensure_computed()
            if state_cache.get("engine_error"):
                return {"ok": False, "error": state_cache["engine_error"]}
            m = state_cache["metrics"]
            return {"ok": True, "stress": m["stress"], "shadow": m["shadow"], "benchmark_oos_pct": m["benchmark_oos_pct"]}

        async def gate_tool(_args):
            await ensure_computed()
            if state_cache.get("engine_error"):
                gate = {"passed": False, "score": -999.0, "checks": [], "reasons": [state_cache["engine_error"]],
                        "policy": "code-hard-gate-v1", "status": "engine_data_error"}
            else:
                gate = evaluate_gate(state_cache["metrics"], gate_cfg)
            state_cache["gate"] = gate
            state_cache["gate_tool_called"] = True
            return gate

        tools = [
            ReactTool("run_portfolio_backtest", "执行并归档候选的本地组合回测，返回样本外收益、回撤、平仓笔数",
                      {"type": "object", "properties": {}},
                      backtest_tool, timeout=240),
            ReactTool("run_robustness_and_cost", "执行参数邻域稳健性网格与双倍成本压力测试", {"type": "object", "properties": {}},
                      robust_tool, timeout=240),
            ReactTool("get_stress_and_shadow", "读取双倍成本压力结果与末端留出影子窗口表现", {"type": "object", "properties": {}},
                      stress_holdout_tool, timeout=120),
            ReactTool("evaluate_hard_gate", "调用代码硬门控计算 7 项指标检查与门控分（唯一权威门控结论）",
                      {"type": "object", "properties": {}},
                      gate_tool, timeout=240),
        ]
        schema = {"type": "object", "required": ["summary", "observation_note"],
                  "properties": {"summary": {"type": "string"}, "observation_note": {"type": "string"}},
                  "additionalProperties": False}
        instructions = (
            "你是回测验证器（AI 驱动 ReAct 智能体）。你负责调用确定性验证工具获取真实测量值，不能编造数字。"
            "流程建议：先 run_portfolio_backtest，再按需要调用 run_robustness_and_cost、get_stress_and_shadow，"
            "最后必须调用 evaluate_hard_gate 获取代码硬门控结果（这是唯一权威门控结论，你的文字不能推翻它）。"
            "随后输出 final：summary（中文概括实测关键数值与区间，150字内）和 observation_note（观察到的风险或异常说明，120字内）。"
        )
        task = {"hypothesis": {"template": hyp["template"], "spec": hyp["spec"], "thesis": hyp["thesis"]},
                "gate_thresholds": gate_cfg, "window": {"start": camp["start"], "end": camp["end"]}}

        try:
            result, _tid = await self._invoke_react(
                client, account, cid, hyp["generation"], "validator", hyp["id"], run_id,
                instructions=instructions, task=task, tools=tools, final_schema=schema,
                effort=state["effort"], model_config=state["model_config"],
                max_steps=10, timeout_seconds=600,
                validate_final=lambda f: None if state_cache["gate_tool_called"]
                else "尚未调用 evaluate_hard_gate 工具；禁止凭空给出验证结论，请先调用工具")
            gate = state_cache["gate"]
            metrics = state_cache["metrics"]
            run_status = "error" if gate.get("status") == "engine_data_error" else "done"
            store.update_run_result(run_id, (state_cache.get("saved") or {}).get("id"), metrics, gate, run_status)
            if state_cache.get("saved"):
                store.set_run_definition(run_id, definition_id, 1, def_name)
            hyp_status = "error" if run_status == "error" else ("gate_passed" if gate["passed"] else "gate_failed")
            store.update_hypothesis(hyp["id"], status=hyp_status)
            if gate["passed"]:
                current_champion = store.get_campaign(client, account, cid)["champion_id"]
                best_score = None
                if current_champion and current_champion != hyp["id"]:
                    for r in store.list_runs(cid):
                        if r["hypothesis_id"] == current_champion and r["gate"]:
                            best_score = r["gate"].get("score")
                if current_champion in (None, hyp["id"]) or best_score is None or gate["score"] > best_score:
                    store.update_campaign(cid, champion_id=hyp["id"])
            try:
                await self._attribute_with_react(client, account, camp, hyp, run_id, metrics, gate, roles["attribution"])
            except ReactAgentError:
                pass
            return "passed" if gate["passed"] else "failed"
        except ReactAgentError as exc:
            metrics = {"error": f"AI 验证智能体未完成：{str(exc)[:200]}", "windows": {}}
            gate = {"passed": False, "score": -999.0, "checks": [], "reasons": [str(exc)[:200]],
                    "policy": "code-hard-gate-v1", "status": "ai_error"}
            store.update_run_result(run_id, None, metrics, gate, "ai_error")
            store.update_hypothesis(hyp["id"], status="ai_error")
            return "ai_error"

    async def _attribute_with_react(self, client, account, camp, hyp, run_id, metrics, gate, state):
        facts = attribution_facts(hyp, metrics, gate)
        run_row = next((r for r in self.store.list_runs(camp["id"]) if r["id"] == run_id), None)
        backtest_run_id = run_row["backtest_run_id"] if run_row else None

        def breakdown_tool(_args):
            return {"train": (metrics.get("train") or {}).get("stats"), "oos": (metrics.get("oos") or {}).get("stats"),
                    "oos_sharpe": (metrics.get("oos") or {}).get("sharpe"), "shadow": (metrics.get("shadow") or {}).get("stats"),
                    "stress_return_pct": (metrics.get("stress") or {}).get("return_pct"),
                    "benchmark_oos_pct": metrics.get("benchmark_oos_pct"), "windows": metrics.get("windows"),
                    "engine_error": metrics.get("error"), "gate_passed": gate.get("passed"),
                    "gate_score": gate.get("score"), "failed_reasons": gate.get("reasons", [])[:5]}

        tools = [
            ReactTool("get_validation_breakdown", "读取本候选样本内/样本外/留出/成本压力实测指标与未过门控原因",
                      {"type": "object", "properties": {}}, breakdown_tool),
            ReactTool("get_similar_experience", "检索与该模板同族的历史归因记忆",
                      {"type": "object", "properties": {"limit": {"type": "integer", "minimum": 1, "maximum": 8}}},
                      lambda args: self.store.compact_memory_cards(client, account, int(args.get("limit", 4)),
                                                                   pattern_key=facts["pattern_key"])),
        ]
        allowed_modes = ["alpha_confirmed", "none"] if gate.get("passed") else [
            m for m in FAILURE_MODES if m not in ("alpha_confirmed", "none")]
        schema = {"type": "object", "required": ["failure_mode", "summary", "lesson", "suggested_next_direction"],
                  "properties": {"failure_mode": {"type": "string", "enum": allowed_modes},
                                 "summary": {"type": "string"}, "lesson": {"type": "string"},
                                 "suggested_next_direction": {"type": "string"}},
                  "additionalProperties": False}
        instructions = (
            "你是归因分析师（AI 驱动 ReAct 智能体）。先调用 get_validation_breakdown 读取实测指标，必要时调用历史经验工具对比，"
            "再用中文给出客观归因：summary（当前假设成败归因结论，150字内，区分事实与推断）、lesson（可复用经验，100字内）、"
            "suggested_next_direction（下一轮最值得验证的方向，80字内）。门控结果由代码给定不可更改。"
        )
        result, _tid = await self._invoke_react(
            client, account, camp["id"], hyp["generation"], "attribution", hyp["id"], run_id,
            instructions=instructions, task={"thesis": hyp["thesis"], "spec": hyp["spec"]},
            tools=tools, final_schema=schema, effort=state["effort"], model_config=state["model_config"],
            max_steps=6, timeout_seconds=180,
            validate_final=lambda f: None if f["summary"].strip() and f["lesson"].strip() else "summary 与 lesson 不能为空")
        final = result["final"]
        attribution = {**facts, "failure_mode": final["failure_mode"],
                       "summary": f"{TEMPLATE_LABELS[hyp['template']]}：{final['summary'][:300]}"}
        note = f"{final['lesson'][:180]}｜下一步：{final['suggested_next_direction'][:140]}"
        return self.store.save_memory(client, account, camp["id"], hyp["id"], hyp["regime"]["tag"], attribution,
                                      {"backtest_run_id": backtest_run_id, "react": True}, note=note)


    async def promote(self, app, client, account, campaign_id, hypothesis_id):
        store = self.store
        store.get_campaign(client, account, campaign_id)
        hyp = store.get_hypothesis(client, account, campaign_id, hypothesis_id)
        runs = [r for r in store.list_runs(campaign_id)
                if r["hypothesis_id"] == hyp["id"] and r["backtest_run_id"]]
        if not runs:
            raise HTTPException(422, "该假设尚无已归档的回测记录")
        run = runs[-1]
        if run["paper_strategy_id"]:
            paper = next((p for p in app.state.paper_strategies.list(client, account)
                          if p["id"] == run["paper_strategy_id"]), None)
            return {"definition": {"id": run["definition_id"], "revision": run["definition_revision"],
                                   "name": run["definition_name"]},
                    "paper_strategy": paper, "campaign_id": campaign_id}
        if hyp["status"] != "gate_passed" or not run["gate"] or not run["gate"]["passed"]:
            raise HTTPException(422, "仅通过全部硬门控且未经红队否决的候选策略可以晋级模拟盘")
        row = app.state.portfolio_runs.get(client, account, run["backtest_run_id"])
        frozen = json.loads(decompress(row["input"]))
        result = json.loads(decompress(row["result"]))
        definition_id = run["definition_id"] or str(uuid4())
        definition_name = run["definition_name"] or f"进化 · {TEMPLATE_LABELS[hyp['template']]}"
        try:
            published = app.state.portfolio_runs.definitions.publish(
                client, account, {"id": definition_id, "base_revision": 0, "name": definition_name, "spec": hyp["spec"]},
                symbols_for)
            paper = app.state.paper_strategies.deploy(client, account, frozen, result, hyp["spec"]["variant"])
        except ValueError as exc:
            raise HTTPException(422, str(exc)) from exc
        store.link_deployment(run["id"], published["id"], published["revision"], published["name"], paper["id"])
        self.refresh_summary_text(client, account, campaign_id)
        return {"definition": published, "paper_strategy": paper, "campaign_id": campaign_id}

    def refresh_summary_text(self, client, account, campaign_id):
        store = self.store
        final = store.get_campaign(client, account, campaign_id)
        hyps = store.list_hypotheses(campaign_id)
        passed = sum(1 for h in hyps if h["status"] == "gate_passed")
        deployed = sum(1 for r in store.list_runs(campaign_id) if r["paper_strategy_id"])
        summary = (f"完成 {final['completed_generations']} 代进化，累计 {len(hyps)} 个假设："
                   f"{passed} 个通过全部硬门控、{deployed} 个已部署模拟策略；"
                   f"{'当前存在冠军候选' if final.get('champion_id') else '本轮未产生通过全部门控的冠军'}。")
        store.update_campaign(campaign_id, summary=summary)

    def live_paper_snapshots(self, app, client, account, campaign_id):
        snapshots = {}
        calendar = app.state.station_history.calendar
        warehouse = getattr(app.state, "warehouse", None)
        cutoff = last_closed_session(calendar, now_cn())
        for run in self.store.list_runs(campaign_id):
            ps_id = run["paper_strategy_id"]
            if not ps_id or ps_id in snapshots:
                continue
            strategy = app.state.paper_strategies.owned(client, account, ps_id)
            report = paper_performance_report(self.db, strategy, warehouse, calendar, cutoff)
            summary = report["summary"]
            snapshots[ps_id] = {
                "paper_strategy_id": ps_id, "hypothesis_id": run["hypothesis_id"], "as_of": str(report["as_of"]),
                "summary": {k: summary.get(k) for k in ("pnl", "realized", "unrealized", "drawdown", "open", "marked",
                                                       "complete_days", "closed", "intervened")},
                "counts": report["counts"], "days": len(report["daily"]),
            }
        return snapshots

    async def record_paper_memories(self, app, client, account, campaign_id):
        snapshots = self.live_paper_snapshots(app, client, account, campaign_id)
        runs_by_id = {r["paper_strategy_id"]: r for r in self.store.list_runs(campaign_id) if r["paper_strategy_id"]}
        roles = self._role_states(app, client, account)
        if roles["attribution"]["model_config"] is None:
            return {"strategies": len(snapshots), "memories_added": 0, "snapshots": snapshots,
                    "warning": "未配置可用 AI 模型，未写入 AI 归因记忆卡。"}
        created = 0
        for ps_id, snap in snapshots.items():
            if snap["summary"].get("complete_days", 0) < 3:
                continue
            as_of = snap["as_of"]
            dedupe_key = f"paper:{ps_id}:{as_of}"
            if self.store.memory_exists_for_pattern(client, account, dedupe_key):
                continue
            run = runs_by_id[ps_id]
            pnl = snap["summary"].get("pnl")
            positive = isinstance(pnl, (int, float)) and pnl >= 0
            backtest = (run.get("metrics") or {}).get("oos", {}).get("stats", {})

            def snap_tool(_args, snap=snap):
                return snap["summary"]

            tools = [
                ReactTool("get_live_paper_summary", "读取模拟策略前向真实模拟成交绩效汇总",
                          {"type": "object", "properties": {}}, snap_tool),
                ReactTool("get_backtest_reference", "读取晋级前回测样本外基准参考值", {"type": "object", "properties": {}},
                          lambda args, b=backtest: b),
            ]
            schema = {"type": "object", "required": ["failure_mode", "summary", "lesson", "suggested_next_direction"],
                      "properties": {"failure_mode": {"type": "string", "enum": list(FAILURE_MODES)},
                                     "summary": {"type": "string"}, "lesson": {"type": "string"},
                                     "suggested_next_direction": {"type": "string"}}, "additionalProperties": False}
            try:
                result, _tid = await self._invoke_react(
                    client, account, campaign_id, max(1, run.get("generation") or 1) if "generation" in run else 1,
                    "attribution", run["hypothesis_id"], run["id"],
                    instructions="你是归因分析师（AI ReAct）。先调用工具读取模拟盘前向绩效与回测参考，"
                                "再用中文做前向归因（区分滑点/持仓/信号，120字内）。",
                    task={"paper_strategy_id": ps_id, "as_of": as_of, "pnl_fen": pnl},
                    tools=tools, final_schema=schema, effort=roles["attribution"]["effort"],
                    model_config=roles["attribution"]["model_config"], max_steps=5, timeout_seconds=150)
                final = result["final"]
            except ReactAgentError:
                continue
            attribution = {"pattern_key": dedupe_key, "outcome": "success" if positive else "failure",
                           "failure_mode": final["failure_mode"],
                           "summary": f"模拟盘前向核对（截至 {as_of}）：{final['summary'][:240]}",
                           "confidence": 0.7, "sample_count": max(1, snap["summary"].get("closed", 0) or 0),
                           "evidence": {"paper_strategy_id": ps_id, "backtest_run_id": run["backtest_run_id"],
                                        "as_of": as_of, "summary": snap["summary"]}}
            self.store.save_memory(client, account, campaign_id, run["hypothesis_id"], "live_paper", attribution,
                                   note=f"{final['lesson'][:160]}｜下一步：{final['suggested_next_direction'][:120]}")
            created += 1
        return {"strategies": len(snapshots), "memories_added": created, "snapshots": snapshots}


def evolution_engine(request):
    app = request.app
    runs_store = app.state.portfolio_runs
    engine = getattr(app.state, "evolution", None)
    if engine is None or engine.db is not runs_store.db:
        engine = EvolutionEngine(runs_store.db)
        app.state.evolution = engine
    return engine


@router.get("/overview", response_model=dict[str, Any])
def overview(request: Request, account: str):
    client = local_client(request, account, "进化实验")
    engine = evolution_engine(request)
    config = model_config_for(request)
    return {"campaigns": engine.store.list_campaigns(client, account),
            "roles": roles_public(request, client, account, engine.store),
            "defaults": {**CAMPAIGN_DEFAULTS, "gate": dict(DEFAULT_GATE)},
            "gate_fields": {key: {"kind": kind, "min": low, "max": high} for key, (kind, low, high) in GATE_RULES.items()},
            "templates": strategy_catalog(),
            "model": {"configured": config is not None,
                      "provider": config.provider if config else None,
                      "model": config.model if config else None}}


@router.get("/roles", response_model=dict[str, Any])
def list_roles(request: Request, account: str):
    client = local_client(request, account, "进化实验")
    engine = evolution_engine(request)
    config = model_config_for(request)
    return {"roles": roles_public(request, client, account, engine.store),
            "model": {"configured": config is not None,
                      "provider": config.provider if config else None,
                      "model": config.model if config else None}}


@router.put("/roles/{role}", response_model=dict[str, Any])
async def update_role(request: Request, role: str, account: str):
    if role not in ROLE_IDS:
        raise HTTPException(404, "找不到该智能体角色")
    body = await body_for(request, "角色模型设置")
    client = local_client(request, account, "进化实验")
    engine = evolution_engine(request)
    meta = next(r for r in ROLE_CATALOG if r["id"] == role)
    effort = body.get("reasoning_effort", meta["default_effort"])
    use_model = body.get("use_model", meta["default_use_model"])
    if not isinstance(effort, str) or effort not in EFFORTS:
        raise HTTPException(422, "推理强度须为 low、medium、high 或留空")
    if type(use_model) is not bool:
        raise HTTPException(422, "use_model 须为布尔值")
    if not use_model:
        raise HTTPException(422, "全部角色均为 AI 驱动 ReAct 智能体，不能关闭模型调用")
    engine.store.save_role_override(client, account, role, effort, True)
    return {"roles": roles_public(request, client, account, engine.store)}


@router.post("/campaigns", status_code=201, response_model=dict[str, Any])
async def create_campaign(request: Request, account: str):
    body = await body_for(request, "进化计划", max_bytes=8 * 1024 * 1024)
    client = local_client(request, account, "进化实验")
    engine = evolution_engine(request)
    auto_start = body.get("auto_start", False)
    if type(auto_start) is not bool:
        raise HTTPException(422, "auto_start 须为布尔值")
    campaign = engine.create_campaign(request, client, account, body)
    if auto_start:
        await engine.start(request.app, client, account, campaign["id"], wait=False)
    return engine.detail(request, client, account, campaign["id"])


@router.get("/campaigns/{campaign_id}", response_model=dict[str, Any])
def get_campaign(request: Request, campaign_id: str, account: str):
    client = local_client(request, account, "进化实验")
    engine = evolution_engine(request)
    engine.store.get_campaign(client, account, campaign_id)
    return engine.detail(request, client, account, campaign_id)


@router.post("/campaigns/{campaign_id}/start", response_model=dict[str, Any])
async def start_campaign(request: Request, campaign_id: str, account: str):
    body = await body_for(request, "启动进化计划")
    client = local_client(request, account, "进化实验")
    engine = evolution_engine(request)
    engine.store.get_campaign(client, account, campaign_id)
    wait = body.get("wait", False)
    if type(wait) is not bool:
        raise HTTPException(422, "wait 须为布尔值")
    await engine.start(request.app, client, account, campaign_id, wait=wait)
    return engine.detail(request, client, account, campaign_id)


@router.post("/campaigns/{campaign_id}/pause", response_model=dict[str, Any])
async def pause_campaign(request: Request, campaign_id: str, account: str):
    await body_for(request, "暂停进化计划")
    def _fw_db_work():
        client = local_client(request, account, "进化实验")
        engine = evolution_engine(request)
        engine.pause(client, account, campaign_id)
        return engine.detail(request, client, account, campaign_id)
    return await run_in_threadpool(_fw_db_work)


@router.post("/campaigns/{campaign_id}/promote", response_model=dict[str, Any])
async def promote_campaign(request: Request, campaign_id: str, account: str):
    body = await body_for(request, "晋级模拟盘")
    client = local_client(request, account, "进化实验")
    engine = evolution_engine(request)
    engine.store.get_campaign(client, account, campaign_id)
    hypothesis_id = body.get("hypothesis_id")
    if not isinstance(hypothesis_id, str) or not 1 <= len(hypothesis_id) <= 64:
        raise HTTPException(422, "请选择要晋级的假设 hypothesis_id")
    try:
        UUID(hypothesis_id)
    except ValueError as exc:
        raise HTTPException(422, "假设标识格式无效") from exc
    result = await engine.promote(request.app, client, account, campaign_id, hypothesis_id)
    return {**result, "detail": engine.detail(request, client, account, campaign_id)}


@router.post("/campaigns/{campaign_id}/sync-paper", response_model=dict[str, Any])
async def sync_paper(request: Request, campaign_id: str, account: str):
    await body_for(request, "同步模拟盘复盘")
    client = local_client(request, account, "进化实验")
    engine = evolution_engine(request)
    engine.store.get_campaign(client, account, campaign_id)
    try:
        summary = await engine.record_paper_memories(request.app, client, account, campaign_id)
    except (ValueError, RuntimeError) as exc:
        raise HTTPException(422, str(exc)) from exc
    return {**summary, "detail": engine.detail(request, client, account, campaign_id)}


@router.get("/campaigns/{campaign_id}/traces/{trace_id}", response_model=dict[str, Any])
def get_trace_detail(request: Request, campaign_id: str, trace_id: str, account: str):
    client = local_client(request, account, "进化实验")
    engine = evolution_engine(request)
    engine.store.get_campaign(client, account, campaign_id)
    return engine.store.get_agent_trace(client, account, campaign_id, trace_id)


@router.delete("/campaigns/{campaign_id}", response_model=dict[str, Any])
def delete_campaign(request: Request, campaign_id: str, account: str):
    client = local_client(request, account, "进化实验")
    engine = evolution_engine(request)
    task = engine.tasks.get(campaign_id)
    if task is not None and not task.done():
        raise HTTPException(409, "进化计划仍在运行，请先暂停再删除")
    engine.store.delete_campaign(client, account, campaign_id)
    return {"deleted": True, "id": campaign_id}
