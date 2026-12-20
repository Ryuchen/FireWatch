"""Forward simulation from a frozen portfolio strategy and verified opening quotes."""

import asyncio
from datetime import datetime, time, timedelta
from decimal import Decimal
from gzip import decompress
import json
import logging
from math import isfinite
import sqlite3
from uuid import uuid4

import httpx
from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import JSONResponse
from starlette.concurrency import run_in_threadpool

import firewatch_paper_controls as account_controls
import firewatch_paper_orders as journal
from firewatch_paper import cents, trade_fields
from firewatch_portfolio import (BENCHMARK, COMPLETE_RANKING, MAX_SYMBOLS, RULES, build_signals,
                                 checked_bars, entry_signal, exit_reason, fee, fill_warehouse_gaps, first_adjustment_change,
                                 is_concentration_winner, memberships_on, rule_version, signal_reason, strategy_engine,
                                 warehouse_window)
from firewatch_sources import CN, MINUTE_URL, fetch_quotes
from firewatch_paper_liquidity import BOOK_IOC, match_book, matching_mode
from firewatch_station_history import CLOSE
from firewatch_strategy_performance import performance_report
from firewatch_strategy_risk import EXPOSURES, budget_fit_lots, has_exposure_limit, matched_entry, sized_entry
from firewatch_http import body_for
from firewatch_tracking import local_client

router = APIRouter(prefix="/api/paper/strategies")
OPEN = time(9, 30)
EXECUTION_END = journal.EXECUTION_END
RETRY_DELAY = timedelta(minutes=5)
WORKER_LEASE = timedelta(minutes=2)
log = logging.getLogger(__name__)


class PlanDataPending(ValueError):
    """The target session is known and the data can still arrive before its open."""


def now_cn():
    return datetime.now(CN)


def last_closed_session(calendar, at):
    today = at.date()
    day = today if at.time() >= CLOSE else today - timedelta(days=1)
    while day.year in calendar.years and not calendar.is_open(day):
        day -= timedelta(days=1)
    if day.year not in calendar.years:
        raise HTTPException(422, "缺少已核验的 A 股交易日历")
    return day


def next_plan_days(calendar, at):
    day = last_closed_session(calendar, at)
    execution = calendar.upcoming(datetime.combine(day, CLOSE, CN), OPEN)
    if execution is None:
        raise HTTPException(422, "缺少下一交易日的已核验日历")
    if at >= execution:
        raise HTTPException(409, "本次计划须在开盘前生成。收盘后可生成下一交易日计划。")
    return str(day), str(execution.date())


def executable(day, at):
    return str(at.date()) == day and OPEN <= at.time() < EXECUTION_END


def expired(day, at):
    return at >= journal.deadline(day)


def opening_evidence(quote, at, previous_close, symbol=None, *, book_ioc=False):
    if not quote or quote.get("source") != "tencent":
        return "未收到腾讯财经开盘行情"
    if symbol is not None and (quote.get("symbol") != symbol or quote.get("quote_currency", quote.get("currency")) != "CNY"):
        return "开盘快照的标的或币种不符"
    try:
        stamp = datetime.fromisoformat(quote["as_of"])
        if stamp.tzinfo is None:
            return "开盘快照缺少时区"
        stamp = stamp.astimezone(CN)
        opening, previous = quote["open"], quote["previous_close"]
        volume = quote["volume"]
        if not all(type(value) in (int, float) and isfinite(value) and value > 0 for value in (opening, previous, volume)):
            return "开盘价或成交量不可用"
    except (KeyError, ValueError, TypeError):
        return "开盘快照无效"
    if book_ioc and (stamp > at or stamp.time() >= EXECUTION_END):
        return "盘口快照晚于确认时点或超出开盘窗口"
    if stamp.date() != at.date() or stamp.time() < OPEN or not -3 <= (at - stamp).total_seconds() <= 30:
        return "开盘快照已过期或尚未进入连续交易"
    if previous_close is None:
        return "缺少信号日不复权收盘价"
    if abs(previous - previous_close) >= 0.011:
        return "前收盘价与计划不符，需核对除权或行情变更"
    return None


def confirm_open(quote, at, previous_close, side, rules=RULES, *, symbol=None, book_ioc=False):
    issue = opening_evidence(quote, at, previous_close, symbol, book_ioc=book_ioc)
    if issue:
        return issue
    reference = Decimal(str(quote["previous_close"]))
    protection = Decimal(rules["open_protection_pct"]) / 100
    price = cents(Decimal(str(quote["open"])))
    if (side == "buy" and price >= cents(reference * (1 + protection))
            or side == "sell" and price <= cents(reference * (1 - protection))):
        return "触及模拟开盘保护"
    return None


def strategy_version(config, variant):
    engine = strategy_engine(config)
    return engine, rule_version(config, engine, top_only=variant == "top")


def check_revision(payload, revision):
    if "revision" not in payload and revision is None:
        return
    if type(revision) is not int or revision != payload.get("revision", 0):
        raise HTTPException(409, "计划已更新，请刷新核对最新委托后再确认")


class PaperStrategies:
    def __init__(self, paper):
        self.paper = paper
        self.db = paper.db
        self.db.executescript("""
            CREATE TABLE IF NOT EXISTS paper_strategies (
                id TEXT PRIMARY KEY, client TEXT NOT NULL, account TEXT NOT NULL, run TEXT NOT NULL,
                variant TEXT NOT NULL, label TEXT NOT NULL, version TEXT NOT NULL, config TEXT NOT NULL,
                UNIQUE(client,account,run,variant)
            );
            CREATE TABLE IF NOT EXISTS paper_strategy_plans (
                id TEXT PRIMARY KEY, strategy TEXT NOT NULL REFERENCES paper_strategies ON DELETE CASCADE,
                signal_day TEXT NOT NULL, execution_day TEXT NOT NULL, payload TEXT NOT NULL,
                outcome TEXT, executed_at TEXT, UNIQUE(strategy,signal_day)
            );
            CREATE TABLE IF NOT EXISTS paper_strategy_lots (
                strategy TEXT NOT NULL REFERENCES paper_strategies ON DELETE CASCADE, symbol TEXT NOT NULL,
                buy_id INTEGER NOT NULL, opened TEXT NOT NULL, signal_day TEXT NOT NULL, level REAL NOT NULL,
                PRIMARY KEY(strategy,symbol)
            );
            CREATE TABLE IF NOT EXISTS paper_strategy_plan_jobs (
                strategy TEXT NOT NULL REFERENCES paper_strategies ON DELETE CASCADE,
                signal_day TEXT NOT NULL, execution_day TEXT NOT NULL, state TEXT NOT NULL,
                retry_at INTEGER NOT NULL, claim INTEGER NOT NULL DEFAULT 0, message TEXT,
                PRIMARY KEY(strategy,signal_day)
            );
        """)
        if "last_fill_id" not in {row[1] for row in self.db.execute("PRAGMA table_info(paper_strategy_lots)")}:
            self.db.execute("ALTER TABLE paper_strategy_lots ADD COLUMN last_fill_id INTEGER")
        journal.initialize(self.db)
        account_controls.initialize(self.db)

    def list(self, client, account):
        rows = self.db.execute("SELECT id,run,variant,label,version,config FROM paper_strategies "
                               "WHERE client=? AND account=? ORDER BY rowid DESC", (client, account))
        return [self.public(row) for row in rows]

    def public(self, row):
        config = json.loads(row["config"])
        rules = config.get("definition", {}).get("spec", {}).get("rules", RULES)
        result = {key: row[key] for key in ("id", "run", "variant", "label", "version")} | {
            "symbols": len(config["names"]), "historical_groups": sum("catalog_board" in group for group in config["groups"]),
            "sizing_rules": {key: rules[key] for key in ("position_pct", "positions", "reserve_pct", *EXPOSURES) if key in rules}}
        if definition := config.get("definition"):
            result["definition"] = {key: definition[key] for key in ("id", "name", "revision")}
        return result

    def deploy(self, client, account, frozen, result, variant):
        if variant not in ("all", "top"):
            raise HTTPException(422, "请选择一版固定回测规则")
        if frozen.get("definition") and frozen["definition"]["spec"]["variant"] != variant:
            raise HTTPException(422, "请按已保存策略版本的入场规则接入模拟盘")
        engine, version = strategy_version(frozen, variant)
        if result["engine"] != engine or not any(row["id"] == variant and row["strategy_version"] == version
                                                for row in result["variants"]):
            raise HTTPException(409, "此回测的规则版本已变更，请复跑后再创建模拟策略")
        groups = [({"catalog_board": group["catalog_board"], "name": group["name"]} if "catalog_board" in group else group)
                  for group in frozen.get("groups", [])]
        config = {"names": frozen["names"], "groups": groups}
        for key in ("ranking_policy", "definition"):
            if key in frozen:
                config[key] = frozen[key]
        with self.db:
            self.db.execute("INSERT OR IGNORE INTO paper_strategies VALUES (?,?,?,?,?,?,?,?)",
                            (str(uuid4()), client, account, result["id"], variant, result["label"] or "A 股样本",
                             version, json.dumps(config, ensure_ascii=False)))
            row = self.db.execute("SELECT * FROM paper_strategies WHERE client=? AND account=? AND run=? AND variant=?",
                                  (client, account, result["id"], variant)).fetchone()
        return self.public(row)

    def owned(self, client, account, strategy):
        row = self.db.execute("SELECT * FROM paper_strategies WHERE id=? AND client=? AND account=?",
                              (strategy, client, account)).fetchone()
        if row is None:
            raise HTTPException(404, "找不到该账户的模拟策略")
        return row

    def delete_account(self, client, account):
        self.db.execute("DELETE FROM paper_strategies WHERE client=? AND account=?", (client, account))
        self.db.execute("DELETE FROM paper_strategy_control_events WHERE client=? AND account=?", (client, account))

    def active_config(self, strategy):
        config = json.loads(strategy["config"])
        if strategy_version(config, strategy["variant"])[1] != strategy["version"]:
            raise HTTPException(409, "此策略的规则版本已变更，请从新回测接入")
        return config

    def plan_data(self, row, at):
        payload = json.loads(row["payload"])
        active, cancelled = journal.reviewed_orders(self.db, row["id"], payload["orders"])
        ended = expired(row["execution_day"], at)
        open_plan = row["outcome"] is None
        all_cancelled = bool(cancelled) and not active
        return {**payload, "id": row["id"], "signal_day": row["signal_day"], "execution_day": row["execution_day"],
                "orders": active + cancelled, "outcome": None if open_plan else json.loads(row["outcome"]),
                "executed_at": row["executed_at"], "all_cancelled": all_cancelled,
                "can_cancel": open_plan and not ended and bool(active),
                "can_execute": open_plan and not all_cancelled and executable(row["execution_day"], at),
                "expired": open_plan and not all_cancelled and ended}

    def plans(self, strategy, at):
        return [self.plan_data(row, at) for row in self.db.execute("SELECT * FROM paper_strategy_plans WHERE strategy=? "
                                                                 "ORDER BY signal_day DESC LIMIT 20", (strategy,))]

    def plan(self, strategy, plan_id):
        row = self.db.execute("SELECT * FROM paper_strategy_plans WHERE id=? AND strategy=?", (plan_id, strategy)).fetchone()
        if row is None:
            raise HTTPException(404, "找不到该策略的模拟计划")
        return row

    def existing(self, strategy, day):
        return self.db.execute("SELECT * FROM paper_strategy_plans WHERE strategy=? AND signal_day=?",
                               (strategy, day)).fetchone()

    def job(self, strategy, day=None):
        return self.db.execute("""SELECT j.* FROM paper_strategy_plan_jobs j
            WHERE strategy=? AND (signal_day=? OR (? IS NULL AND NOT EXISTS (
                SELECT 1 FROM paper_strategy_plans p WHERE p.strategy=j.strategy AND p.signal_day>j.signal_day
            ))) ORDER BY signal_day DESC LIMIT 1""",
                               (strategy, day, day)).fetchone()

    def job_data(self, row, at):
        if row is None:
            return None
        deadline = datetime.combine(datetime.fromisoformat(row["execution_day"]).date(), OPEN, CN)
        awaiting = row["state"] in ("waiting", "checking")
        status = "expired" if awaiting and at >= deadline else row["state"]
        retry = datetime.fromtimestamp(row["retry_at"], CN)
        return {"status": status, "partial_plan": self.existing(row["strategy"], row["signal_day"]) is not None,
                "signal_day": row["signal_day"], "execution_day": row["execution_day"],
                "message": row["message"], "retry_at": retry.isoformat() if status == "waiting" else None}

    def enqueue(self, strategy, day, execution_day, at):
        with self.db:
            self.db.execute("""INSERT INTO paper_strategy_plan_jobs
                (strategy,signal_day,execution_day,state,retry_at) VALUES(?,?,?,'waiting',?)
                ON CONFLICT(strategy,signal_day) DO UPDATE SET state='waiting',retry_at=excluded.retry_at,message=NULL
                WHERE paper_strategy_plan_jobs.state='failed'""",
                            (strategy, day, execution_day, int(at.timestamp())))

    def due(self, at):
        return self.db.execute("""SELECT * FROM paper_strategy_plan_jobs
            WHERE state IN ('waiting','checking') AND retry_at<=? AND
                  (execution_day>? OR (execution_day=? AND ?))
            ORDER BY retry_at,strategy LIMIT 1""",
                               (int(at.timestamp()), str(at.date()), str(at.date()), at.time() < OPEN)).fetchone()

    def claim(self, strategy, day, at):
        with self.db:
            cursor = self.db.execute("""UPDATE paper_strategy_plan_jobs
                SET state='checking',retry_at=?,claim=claim+1 WHERE strategy=? AND signal_day=?
                AND state IN ('waiting','checking') AND retry_at<=?""",
                                     (int((at + WORKER_LEASE).timestamp()), strategy, day, int(at.timestamp())))
            return self.job(strategy, day) if cursor.rowcount else None

    def finish_job(self, job, at, message, *, failed=False):
        with self.db:
            self.update_job(job, at, message, failed=failed)

    def update_job(self, job, at, message, *, failed=False):
        self.db.execute("""UPDATE paper_strategy_plan_jobs SET state=?,retry_at=?,message=?
            WHERE strategy=? AND signal_day=? AND claim=?""",
                        ("failed" if failed else "waiting", int((at + RETRY_DELAY).timestamp()), message,
                         job["strategy"], job["signal_day"], job["claim"]))

    def save_plan(self, strategy, day, execution_day, payload, *, job=None):
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            at = now_cn()
            if at >= datetime.combine(datetime.fromisoformat(execution_day).date(), OPEN, CN):
                return None
            if job is not None:
                active = self.job(strategy, day)
                if active is None or active["claim"] != job["claim"] or active["state"] != "checking":
                    return None
            existing = self.existing(strategy, day)
            waiting = payload.get("pending_data")
            if existing is not None:
                previous = json.loads(existing["payload"])
                if existing["outcome"] is not None or job is None:
                    return self.plan_data(existing, at)
                orders = journal.latest_by_stock(self.db, existing["id"])
                for order in payload["orders"]:
                    prior = orders.get((order["side"], order["symbol"]))
                    if prior is not None:
                        order["id"] = prior["order_id"]
                revision = previous.pop("revision", 0)
                if previous != payload:
                    payload["revision"] = revision + 1
                    self.db.execute("UPDATE paper_strategy_plans SET payload=? WHERE id=?",
                                    (json.dumps(payload, ensure_ascii=False), existing["id"]))
                    journal.record_instructions(self.db, existing["id"], payload["orders"], at.isoformat(), orders)
            elif not waiting or payload["orders"]:
                if waiting:
                    payload["revision"] = 1
                plan_id = str(uuid4())
                self.db.execute("INSERT INTO paper_strategy_plans(id,strategy,signal_day,execution_day,payload) VALUES(?,?,?,?,?)",
                                (plan_id, strategy, day, execution_day, json.dumps(payload, ensure_ascii=False)))
                journal.record_instructions(self.db, plan_id, payload["orders"], at.isoformat(), {})
            if job is not None:
                if waiting:
                    self.update_job(job, at, waiting)
                else:
                    self.db.execute("DELETE FROM paper_strategy_plan_jobs WHERE strategy=? AND signal_day=?", (strategy, day))
            if waiting and existing is None and not payload["orders"]:
                return None
            return self.plan_data(self.existing(strategy, day), at)

    def cancel_order(self, strategy, plan_id, order_id, revision, reason):
        if not isinstance(reason, str) or len(reason.strip()) > 160:
            raise HTTPException(422, "撤单备注最多 160 个字符")
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            at = now_cn()
            plan = self.plan(strategy, plan_id)
            latest = self.db.execute("""SELECT state,data FROM paper_strategy_order_events
                WHERE plan=? AND order_id=? ORDER BY seq DESC LIMIT 1""", (plan_id, order_id)).fetchone()
            if latest is None:
                raise HTTPException(404, "找不到该计划的委托")
            if latest["state"] == "cancelled":
                return self.plan_data(plan, at)
            if plan["outcome"] is not None or latest["state"] != "pending" or expired(plan["execution_day"], at):
                raise HTTPException(409, "委托已结束，请刷新查看最新状态")
            payload = json.loads(plan["payload"])
            check_revision(payload, revision)
            journal.cancel_instruction(self.db, plan_id, json.loads(latest["data"]), at.isoformat(), reason.strip())
            journal.revise_plan(self.db, plan_id, payload)
            return self.plan_data(self.plan(strategy, plan_id), at)

    def managed_lots(self, strategy):
        return [dict(row) for row in self.db.execute("SELECT * FROM paper_strategy_lots WHERE strategy=? ORDER BY buy_id",
                                                    (strategy,))]

    def held_symbols(self, client, account):
        return {row[0] for row in self.db.execute(
            "SELECT symbol FROM paper_positions WHERE client=? AND account=? AND currency='CNY'", (client, account))}

    def opening_fill(self, strategy, plan, order, price, quantity, charge, quote, preview, *, remaining_position=0):
        client, account = strategy["client"], strategy["account"]
        symbol, side = order["symbol"], order["side"]
        book_ioc = order.get("matching") == BOOK_IOC
        note = "策略限价一档模拟" if book_ioc else "策略开盘模拟"
        body = {"request_id": order["id"], "symbol": symbol, "side": side, "quantity": quantity,
                "price": format(price.normalize(), "f"), "fee": format(Decimal(charge) / 100, "f"),
                "note": f"{note} · {plan['signal_day']} · {order['reason']}",
                "anchor": f"strategy:{strategy['id']}:{plan['id']}", "quote_as_of": quote["as_of"]}
        if preview:
            if self.db.execute("SELECT id FROM paper_fills WHERE client=? AND account=? AND request=?",
                               (client, account, order["id"])).fetchone():
                raise ValueError("委托标识已对应其他成交，请核对台账")
            trade_fields(body, None, opening_quote=quote, book_ioc=book_ioc)
            return {"state": "ready", "price": body["price"], "amount": cents(price * quantity),
                    "quantity": quantity, "fee": charge, "quote_as_of": quote["as_of"]}
        fill_id = self.paper.record_fill(client, account, body, opening_quote=quote, book_ioc=book_ioc, allow_existing=False)
        fill = self.paper.fill_record(client, account, fill_id)
        if side == "sell" and remaining_position:
            updated = self.db.execute("UPDATE paper_strategy_lots SET last_fill_id=? WHERE strategy=? AND symbol=? AND buy_id=?",
                                      (fill_id, strategy["id"], symbol, order["buy_id"]))
            if not updated.rowcount:
                raise HTTPException(409, "部分卖出的余仓缺少原始策略持仓记录")
        elif side == "sell":
            self.db.execute("DELETE FROM paper_strategy_lots WHERE strategy=? AND symbol=?", (strategy["id"], symbol))
        else:
            self.db.execute("INSERT OR REPLACE INTO paper_strategy_lots(strategy,symbol,buy_id,opened,signal_day,level) "
                            "VALUES(?,?,?,?,?,?)",
                            (strategy["id"], symbol, fill_id, plan["execution_day"], plan["signal_day"], order["level"]))
        return {"state": "filled", "fill_id": fill_id, "price": fill["price"], "quantity": quantity,
                "amount": fill["amount"], "fee": fill["fee"], "quote_as_of": quote["as_of"]}

    def execute(self, strategy, plan_id, quotes, at=None, revision=None, *, preview=False, references=None, matching="open"):
        matching_mode(matching)
        client, account, strategy_id = strategy["client"], strategy["account"], strategy["id"]
        with self.db:
            self.db.execute("BEGIN" if preview else "BEGIN IMMEDIATE")
            at = at or now_cn()
            plan = self.plan(strategy_id, plan_id)
            if plan["outcome"] is not None:
                if preview:
                    raise HTTPException(409, "计划已执行，请查看成交结果")
                return self.plan_data(plan, at)
            config = self.active_config(strategy)
            rules = config.get("definition", {}).get("spec", {}).get("rules", RULES)
            if not executable(plan["execution_day"], at):
                raise HTTPException(409, "请在计划执行日 09:30 至 09:45（上海时间）确认模拟成交")
            payload = json.loads(plan["payload"])
            check_revision(payload, revision)
            orders, cancelled = journal.reviewed_orders(self.db, plan_id, payload["orders"])
            if not orders and cancelled:
                raise HTTPException(409, "当前计划的委托均已撤回")
            paused_by = account_controls.paused_by(self.db, client, account)
            if not quotes and any(order["side"] == "sell" or not paused_by for order in orders):
                raise HTTPException(502, "开盘行情暂不可用，请在执行窗口内重试")
            snapshot = self.paper.snapshot(client, account)
            wallet = next((row for row in snapshot["wallets"] if row["currency"] == "CNY"), None)
            if wallet is None:
                raise HTTPException(409, "请先转入人民币模拟资金")
            positions = {row["symbol"]: row["quantity"] for row in snapshot["positions"] if row["currency"] == "CNY"}
            capital = max(wallet["net_contributions"], 0)
            # Keep each reviewed plan's risk ceiling when there are deposits between review and execution.
            capital = min(capital, payload["capital"])
            reserve = capital * rules["reserve_pct"] // 100
            cap = capital * rules["position_pct"] // 100
            latest = self.paper.latest_fills(client, account, positions.keys())
            cash = wallet["cash"]
            check_exposure = has_exposure_limit(rules)
            marks, mark_issues = {}, {}
            if check_exposure:
                closes = {**(references or {}), **payload.get("risk_closes", {})}
                closes.update((o["symbol"], o["reference"]) for o in orders)
                for stock in positions.keys() | {o["symbol"] for o in orders}:
                    quote = quotes.get(stock)
                    issue = opening_evidence(quote, at, closes.get(stock), stock, book_ioc=matching == BOOK_IOC)
                    if issue:
                        mark_issues[stock] = issue
                    else:
                        marks[stock] = Decimal(str(quote["open"]))
            outcomes, booked = [], {}
            for order in orders:
                if matching == BOOK_IOC:
                    order = {**order, "matching": matching}
                symbol, side = order["symbol"], order["side"]
                if paused_by and side == "buy":
                    outcomes.append({**order, "state": "blocked", "blocked_reason": "账户已暂停策略开仓", "control_id": paused_by})
                    continue
                quote = quotes.get(symbol)
                prior = positions.get(symbol, 0)
                reason = confirm_open(quote, at, order["reference"], side, rules, symbol=symbol, book_ioc=matching == BOOK_IOC)
                if side == "sell" and (not prior or latest.get(symbol, {}).get("id") != order.get("last_fill_id", order["buy_id"])):
                    reason = "持仓已有其他成交，请手工复核"
                if side == "buy" and (prior or len(positions) >= rules["positions"]):
                    reason = "已有同股持仓" if prior else "达到人民币持仓数量上限"
                if reason:
                    outcomes.append({**order, "state": "blocked", "blocked_reason": reason})
                    continue
                price = Decimal(str(quote["open"]))
                try:
                    if side == "buy" and check_exposure:
                        def buy_fee(amount):
                            return self.paper.trade_fee(client, account, "buy", amount,
                                                       sum(fee(amount, "buy", rules).values()), check_amount=False)
                        quantity, reason, risk = sized_entry(symbol, price, min(cap, cash - reserve), cash, positions,
                                                             marks, mark_issues, payload.get("risk_groups", {}), rules, buy_fee)
                        order = {**order, "risk": risk}
                        if reason:
                            outcomes.append({**order, "state": "blocked", "blocked_reason": reason})
                            continue
                    elif side == "buy":
                        budget = max(0, min(cap, cash - reserve))
                        lot = rules["lot"]
                        def buy_budget_fee(gross):
                            return self.paper.trade_fee(client, account, side, gross, sum(fee(gross, side, rules).values()))
                        quantity = budget_fit_lots(price, lot, budget, buy_budget_fee)
                        if not quantity:
                            outcomes.append({**order, "state": "blocked", "blocked_reason": "可用资金不足一手或须保留现金"})
                            continue
                    else:
                        quantity = prior
                    if matching == BOOK_IOC:
                        price, quantity, evidence, book_key = match_book(self.db, client, account, plan["execution_day"],
                                                                       order, quote, quantity, rules["lot"], booked)
                        order = {**order, **evidence}
                        if not quantity:
                            if "risk" in order:
                                order["risk"] = matched_entry(order["risk"], Decimal(order["limit_price"]), 0, 0, 0)
                            outcomes.append({**order, "state": "unfilled", "quantity": 0, "fee": 0})
                            continue
                    gross = cents(price * quantity)
                    charge = self.paper.trade_fee(client, account, side, gross, sum(fee(gross, side, rules).values()))
                    risk = (matched_entry(order["risk"], Decimal(order["limit_price"]), quantity, gross, charge)
                            if matching == BOOK_IOC and "risk" in order else None)
                    fill = self.opening_fill(strategy, plan, order, price, quantity, charge, quote, preview,
                                             remaining_position=prior - quantity if side == "sell" else 0)
                    if risk is not None:
                        order["risk"] = risk
                except ValueError as exc:
                    if "requested_quantity" in order:
                        order = {**order, "quantity": 0, "remaining_quantity": order["requested_quantity"]}
                        order.pop("remainder_reason", None)
                    outcomes.append({**order, "state": "blocked", "blocked_reason": str(exc)})
                    continue
                if side == "sell":
                    cash += fill["amount"] - fill["fee"]
                    if prior == quantity:
                        del positions[symbol]
                    else:
                        positions[symbol] = prior - quantity
                else:
                    positions[symbol] = quantity
                    cash -= fill["amount"] + fill["fee"]
                if matching == BOOK_IOC:
                    booked[book_key] += quantity
                    if order["remaining_quantity"]:
                        fill["state"] = "partial_ready" if preview else "partial"
                outcomes.append({**order, **fill})
            if preview:
                return {"id": plan_id, "revision": payload.get("revision"), "as_of": at.isoformat(),
                        **({"matching": matching} if matching == BOOK_IOC else {}),
                        "cash_before": wallet["cash"], "cash_after": cash, "orders": outcomes}
            journal.record_receipts(self.db, plan_id, outcomes, at.isoformat())
            outcomes.extend(cancelled)
            if matching == BOOK_IOC:
                payload["matching"] = matching
            self.db.execute("UPDATE paper_strategy_plans SET outcome=?,executed_at=?,payload=? WHERE id=?",
                            (json.dumps(outcomes, ensure_ascii=False), at.isoformat(), json.dumps(payload, ensure_ascii=False), plan_id))
            self.db.execute("DELETE FROM paper_strategy_plan_jobs WHERE strategy=? AND signal_day=?",
                            (strategy_id, plan["signal_day"]))
            return self.plan_data(self.plan(strategy_id, plan_id), at)


async def read_minutes(research, records, cutoff):
    slots = asyncio.Semaphore(6)

    async def read(symbol, record):
        if symbol == BENCHMARK or not record["raw"] or record["raw"][-1]["time"] != cutoff.date().isoformat():
            return
        async with slots:
            try:
                rows, basis, source, _ = await research.series(symbol, "m15", "raw", cutoff)
            except (httpx.HTTPError, ValueError, KeyError, TypeError):
                return
            if rows and basis == "raw" and source and source.partition("?")[0] == MINUTE_URL:
                record["m15"] = rows

    try:
        async with asyncio.timeout(25):
            await asyncio.gather(*(read(symbol, record) for symbol, record in records.items()))
    except TimeoutError:
        pass


def assemble_plan(strategy, history, records, lots, latest, capital):
    day = history["start"]
    definition = history.get("definition", {}).get("spec", {})
    rules = definition.get("rules", RULES)
    template = definition.get("strategy", {"template": "breakout", "parameters": {}})
    cutoff = datetime.fromisoformat(day).date()
    warmup = cutoff - timedelta(days=180)
    benchmark = checked_bars(records.get(BENCHMARK, {}).get("raw", []), warmup, cutoff)
    members = memberships_on(history["groups"], day) if history.get("groups") else history["names"]
    missing_benchmark = bool(members and (len(benchmark) < 2 or benchmark[-1]["date"] != day))
    raw, instruments, skipped = {}, {}, []
    for symbol in history["names"]:
        record = records[symbol]
        prices = checked_bars(record["raw"], warmup, cutoff)
        adjusted = checked_bars(record["qfq"], warmup, cutoff, raw=False)
        days = [row["date"] for row in prices]
        if not days or days[-1] != day or days != [row["date"] for row in adjusted]:
            skipped.append({"symbol": symbol, "reason": "缺少可对齐的当日收盘行情"})
            continue
        raw[symbol] = {row["date"]: row for row in prices}
        m15 = checked_bars(record.get("m15", []), warmup, cutoff, minute=True)
        instruments[symbol] = {"qfq": adjusted, "m15": m15}
    if not raw and history["names"]:
        raise PlanDataPending(f"{day} 尚缺可配对的个股原始和前复权日线 · " + "、".join(sorted(history["names"])))
    signals = build_signals({**history, "benchmark": benchmark,
                             "instruments": {} if missing_benchmark else instruments}, raw)[day]
    skipped.extend({"symbol": row["symbol"], "reason": row["reason"]}
                   for row in signals["rows"] if row["state"] == "excluded")
    skipped.extend({"symbol": row["symbol"], "side": "buy", "rank": row["rank"], "reason": row["entry_reason"]}
                   for row in signals["rows"] if row.get("entry_reason"))
    orders = []
    for lot in lots:
        symbol = lot["symbol"]
        if latest.get(symbol, {}).get("id") != (lot.get("last_fill_id") or lot["buy_id"]):
            skipped.append({"symbol": symbol, "side": "sell", "reason": "持仓已有其他成交，请手工复核"})
            continue
        if symbol not in raw:
            continue
        basis_day = lot["signal_day"]
        adjusted = {row["date"]: row["close"] for row in instruments[symbol]["qfq"]}
        if basis_day not in raw[symbol]:
            skipped.append({"symbol": symbol, "side": "sell", "reason": "缺少入场时的复权依据，请手工复核"})
            continue
        close = raw[symbol][day]["close"]
        raw_closes = {stamp: bar["close"] for stamp, bar in raw[symbol].items()}
        if first_adjustment_change(raw_closes, adjusted, basis_day, lot["opened"], day):
            skipped.append({"symbol": symbol, "side": "sell", "reason": "持仓期间发生复权变化，请手工复核"})
            continue
        held_closes = [(stamp, bar["close"]) for stamp, bar in raw[symbol].items() if lot["opened"] <= stamp <= day]
        factor_row = next((row for row in signals["rows"] if row["symbol"] == symbol), {})
        for held, (stamp, prior_close) in enumerate(held_closes, 1):
            reason = exit_reason(prior_close, lot["level"], held, rules, strategy=template,
                                 factors=factor_row.get("factors"))
            if not reason:
                continue
            orders.append({"id": str(uuid4()), "symbol": symbol, "side": "sell", "buy_id": lot["buy_id"],
                           **({"last_fill_id": lot["last_fill_id"]} if lot.get("last_fill_id") else {}),
                           "reference": close, "level": lot["level"], "holding_sessions": len(held_closes),
                           "exit_signal_day": stamp, "reason": reason})
            break
    confirmed = [row for row in signals["rows"] if entry_signal(row)]
    for row in confirmed:
        symbol = row["symbol"]
        ranks = {key: row[key] for key in ("rank", "group_ranks", "pending_groups") if key in row}
        if strategy["variant"] == "top" and not is_concentration_winner(row, confirmed[0]):
            reason = "成分行情不足，无法确认第一名" if row.get("pending_groups") else "未进入当日集中度限额"
            skipped.append({"symbol": symbol, "side": "buy", **ranks, "reason": reason})
            continue
        orders.append({"id": str(uuid4()), "symbol": symbol, "side": "buy", "reference": raw[symbol][day]["close"],
                       "level": row["prior_high"], "relative_volume": row["rvol"], **ranks, "reason": signal_reason(row)})
    gaps = signals.get("rank_gaps", {})
    strict = strategy["variant"] == "top" and history.get("ranking_policy") == COMPLETE_RANKING
    payload = {"orders": orders, "skipped": skipped, "eligible": signals["eligible"], "sample": len(members),
               "rank_gaps": gaps, "require_complete_ranking": strict, "capital": capital,
               "minute_covered": sum(bool(record["m15"] and record["m15"][-1]["time"].startswith(day))
                                     for symbol, record in instruments.items() if symbol in members)}
    if has_exposure_limit(rules):
        payload["risk_closes"] = {stock: bars[day]["close"] for stock, bars in raw.items()}
        if "group_exposure_pct" in rules:
            payload["risk_groups"] = memberships_on(history["groups"], day)
    reasons = []
    if missing_benchmark:
        reasons.append(f"深证 A 指缺少 {day} 的完整收盘数据")
    elif strict and gaps:
        reasons.extend(f"{group}排名待核对 · " + "、".join(symbols) for group, symbols in gaps.items())
    missing_prices = [symbol for symbol in history["names"] if symbol not in raw and
                      (not strict or symbol not in members)]
    if missing_prices:
        reasons.append("收盘行情待补齐 · " + "、".join(missing_prices))
    if reasons:
        payload["pending_data"] = "。".join(reasons)
    return payload


async def benchmark_source(research, history, records):
    stored = records[BENCHMARK]["raw"]
    day = history["start"]
    if len(stored) >= 2 and stored[-1]["time"] == day:
        return "本地行情仓库"
    begin, end = warehouse_window(history)
    try:
        rows, basis, _ = await research.warehouse_alt(BENCHMARK, "raw", begin, end, "sina")
        if basis == "raw":
            # Keep the fallback series together rather than mixing prices across feeds.
            rows = [{**row, "time": row["time"][:10]} for row in rows
                    if str(begin) <= row["time"][:10] <= day]
            verified = checked_bars(rows, begin, end)
            if len(verified) >= 2 and verified[-1]["date"] == day:
                records[BENCHMARK]["raw"] = verified
                return "新浪财经"
    except (httpx.HTTPError, KeyError, ValueError, TypeError):
        pass
    latest = stored[-1]["time"] if stored else "无"
    raise PlanDataPending(f"深证 A 指缺少 {day} 的完整收盘数据（最近入库 {latest}）")


def funded_capital(store, client, account):
    holdings = store.paper.snapshot(client, account)
    wallet = next((row for row in holdings["wallets"] if row["currency"] == "CNY"), None)
    if wallet is None or wallet["net_contributions"] <= 0:
        raise HTTPException(409, "请先转入人民币模拟资金")
    return wallet["net_contributions"]


def plan_universe(config, day, lots, catalog):
    history = {**config, "start": day, "end": day, "sessions": [day]}
    if not any("catalog_board" in group for group in config["groups"]):
        return history
    if catalog is None:
        raise ValueError("本地概念成分归档未启用")
    groups = []
    for group in config["groups"]:
        if "catalog_board" in group:
            snapshot = catalog.concept_timeline(group["catalog_board"], [day], MAX_SYMBOLS)
            group = {**snapshot, "name": group["name"]}
        groups.append(group)
    members = set(memberships_on(groups, day))
    if len(members) > MAX_SYMBOLS:
        raise ValueError(f"本期板块成分合计超过 {MAX_SYMBOLS} 只，无法生成完整排名")
    # A stock leaving its concept stops competing for entry, but its managed lot still needs exit prices.
    symbols = members | {lot["symbol"] for lot in lots}
    history.update(groups=groups, names={symbol: config["names"].get(symbol, symbol) for symbol in sorted(symbols)})
    return history


async def generate_job(state, strategy, job):
    store = state.paper_strategies
    client, account = strategy["client"], strategy["account"]
    day, execution_day = job["signal_day"], job["execution_day"]
    try:
        capital = funded_capital(store, client, account)
        lots = store.managed_lots(strategy["id"])
        catalog = getattr(state, "catalog_sync", None)
        history = plan_universe(store.active_config(strategy), day, lots, catalog.store if catalog else None)
        records, benchmark = {}, None
        if history["names"]:
            records = await fill_warehouse_gaps(state.warehouse, state.market_research, history)
            if not history["groups"] or memberships_on(history["groups"], day):
                try:
                    benchmark = await benchmark_source(state.market_research, history, records)
                except PlanDataPending:
                    if not lots:
                        raise
            cutoff = datetime.combine(datetime.fromisoformat(day).date(), CLOSE, CN)
            await read_minutes(state.market_research, records, cutoff)
        latest = store.paper.latest_fills(client, account, [lot["symbol"] for lot in lots])
        payload = await run_in_threadpool(assemble_plan, strategy, history, records, lots, latest, capital)
        if "risk_closes" in payload and any(order["side"] == "buy" for order in payload["orders"]):
            held = store.held_symbols(client, account) - payload["risk_closes"].keys()
            payload["risk_closes"].update(await holding_closes(state, held, day))
        payload["benchmark_source"] = benchmark
        if any("membership" in group for group in history["groups"]):
            payload["catalog_membership"] = [{"catalog_board": group["catalog_board"], **group["membership"][0]}
                                             for group in history["groups"] if "membership" in group]
        at = now_cn()
        if at >= datetime.combine(datetime.fromisoformat(execution_day).date(), OPEN, CN):
            store.finish_job(job, at, "已到执行日开盘，补数窗口结束")
            return None
        if next_plan_days(state.station_history.calendar, at) != (day, execution_day):
            raise HTTPException(409, "计划日期已切换，请重新生成")
        return store.save_plan(strategy["id"], day, execution_day, payload, job=job)
    except PlanDataPending as exc:
        store.finish_job(job, now_cn(), str(exc))
    except (HTTPException, ValueError, OverflowError) as exc:
        store.finish_job(job, now_cn(), str(exc.detail) if isinstance(exc, HTTPException) else str(exc), failed=True)
    except asyncio.CancelledError:
        store.finish_job(job, now_cn(), "取数已中断，稍后重试")
        raise
    except Exception:
        log.exception("Paper strategy preparation failed")
        store.finish_job(job, now_cn(), "数据服务暂不可用，稍后重试")
    return None


async def run_due_plan(state, at):
    store = state.paper_strategies
    due = store.due(at)
    if due is None:
        return False
    job = store.claim(due["strategy"], due["signal_day"], at)
    if job is None:
        return False
    strategy = store.db.execute("SELECT * FROM paper_strategies WHERE id=?", (job["strategy"],)).fetchone()
    if strategy is not None:
        await generate_job(state, strategy, job)
    return True


async def run_paper_strategies(state):
    while True:
        try:
            if await run_due_plan(state, now_cn()):
                continue
        except sqlite3.Error:
            log.exception("Could not check the paper strategy plan queue")
        await asyncio.sleep(15)


def service(request, account):
    return request.app.state.paper_strategies, local_client(request, account, "模拟策略")


@router.get("")
async def list_strategies(request: Request, account: str):
    store, client = service(request, account)
    return store.list(client, account)


@router.get("/controls")
async def account_control_status(request: Request, account: str, before: int | None = None):
    store, client = service(request, account)
    return account_controls.status(store.db, client, account, now_cn(), before)


@router.post("/controls")
async def change_account_control(request: Request, account: str):
    body = await body_for(request, "模拟策略风控")
    store, client = service(request, account)
    return account_controls.apply_control(store.db, client, account, body, now_cn)


@router.post("")
async def deploy(request: Request, account: str):
    store, client = service(request, account)
    body = await body_for(request, "模拟策略设置")
    run = body.get("run")
    if not isinstance(run, str) or not 1 <= len(run) <= 64:
        raise HTTPException(422, "请选择一条回测记录")
    row = request.app.state.portfolio_runs.get(client, account, run)
    return store.deploy(client, account, json.loads(decompress(row["input"])),
                        json.loads(decompress(row["result"])), body.get("variant"))


@router.get("/{strategy_id}/plans")
async def list_plans(request: Request, account: str, strategy_id: str):
    store, client = service(request, account)
    store.owned(client, account, strategy_id)
    return store.plans(strategy_id, now_cn())


@router.get("/{strategy_id}/orders")
async def list_orders(request: Request, account: str, strategy_id: str, state: str = "", symbol: str = "",
                      offset: int = 0, sort: str = "day", direction: str = "desc",
                      through: int | None = None, as_of: str | None = None):
    store, client = service(request, account)
    store.owned(client, account, strategy_id)
    return journal.order_page(store.db, strategy_id, now_cn(), state, symbol, offset, sort, direction, through, as_of)


@router.get("/{strategy_id}/plans/{plan_id}/orders/{order_id}/events")
async def order_events(request: Request, account: str, strategy_id: str, plan_id: str, order_id: str):
    store, client = service(request, account)
    store.owned(client, account, strategy_id)
    return journal.trail(store.db, store.plan(strategy_id, plan_id), order_id, now_cn())


@router.post("/{strategy_id}/plans/{plan_id}/orders/{order_id}/cancel")
async def cancel_order(request: Request, account: str, strategy_id: str, plan_id: str, order_id: str):
    body = await body_for(request, "模拟策略撤单")
    store, client = service(request, account)
    store.owned(client, account, strategy_id)
    return store.cancel_order(strategy_id, plan_id, order_id, body.get("revision"), body.get("reason", ""))


@router.get("/{strategy_id}/performance")
async def performance(request: Request, account: str, strategy_id: str):
    store, client = service(request, account)
    strategy = store.owned(client, account, strategy_id)
    state = request.app.state
    calendar = state.station_history.calendar
    return performance_report(store.db, strategy, state.warehouse, calendar, last_closed_session(calendar, now_cn()))


@router.get("/{strategy_id}/plan-status")
async def regeneration_status(request: Request, account: str, strategy_id: str):
    store, client = service(request, account)
    store.owned(client, account, strategy_id)
    return store.job_data(store.job(strategy_id), now_cn())


@router.get("/{strategy_id}/plans/{plan_id}")
async def get_plan(request: Request, account: str, strategy_id: str, plan_id: str):
    store, client = service(request, account)
    store.owned(client, account, strategy_id)
    return store.plan_data(store.plan(strategy_id, plan_id), now_cn())


@router.post("/{strategy_id}/plans")
async def prepare(request: Request, account: str, strategy_id: str):
    store, client = service(request, account)
    await body_for(request, "模拟策略计划")
    strategy = store.owned(client, account, strategy_id)
    state = request.app.state
    at = now_cn()
    calendar = state.station_history.calendar
    day, execution_day = next_plan_days(calendar, at)
    saved = store.existing(strategy_id, day)
    if saved is not None:
        plan = store.plan_data(saved, at)
        if plan["outcome"] is not None or not plan.get("pending_data"):
            return plan
    funded_capital(store, client, account)
    store.active_config(strategy)
    store.enqueue(strategy_id, day, execution_day, at)
    job = store.claim(strategy_id, day, at)
    if job is not None:
        await generate_job(state, strategy, job)
    local_client(request, account, "模拟策略")
    store.owned(client, account, strategy_id)
    saved = store.existing(strategy_id, day)
    status = store.job_data(store.job(strategy_id, day), now_cn())
    if saved is not None:
        plan = store.plan_data(saved, now_cn())
        if status:
            plan["preparation"] = status
        return plan
    if status is None or status["status"] in ("expired", "failed"):
        raise HTTPException(422, (status or {}).get("message") or "计划执行日已切换，请重新生成")
    return JSONResponse(status_code=202, content=status)


async def holding_closes(state, symbols, day):
    """Resolve the signal-day raw close of wallet holdings outside the strategy's priced sample."""
    closes = {}
    target = datetime.fromisoformat(day).date()
    def remember(symbol, rows):
        bars = checked_bars(rows, target, target)
        if bars:
            closes[symbol] = bars[0]["close"]

    for symbol in symbols:
        if state.warehouse is not None:
            try:
                remember(symbol, state.warehouse.rows(symbol, "raw", day, day, provider="tencent"))
            except ValueError:
                continue
    missing = symbols - closes.keys()
    if not missing:
        return closes
    slots = asyncio.Semaphore(4)
    async def fetch(symbol):
        async with slots:
            try:
                rows, basis = await state.market_research.warehouse_page(symbol, "raw", target, target)
                if basis == "raw":
                    remember(symbol, rows)
            except (httpx.HTTPError, KeyError, ValueError, TypeError):
                return
    try:
        async with asyncio.timeout(8):
            await asyncio.gather(*(fetch(symbol) for symbol in sorted(missing)))
    except TimeoutError:
        pass  # Keep the verified references so independent exits can still proceed.
    return closes


async def match_open(request, account, strategy_id, plan_id, *, preview):
    store, client = service(request, account)
    body = await body_for(request, "开盘模拟委托")
    strategy = store.owned(client, account, strategy_id)
    plan = store.plan(strategy_id, plan_id)
    at = now_cn()
    if plan["outcome"] is not None:
        if preview:
            raise HTTPException(409, "计划已执行，请查看成交结果")
        return store.plan_data(plan, at)
    config = store.active_config(strategy)
    if not executable(plan["execution_day"], at):
        raise HTTPException(409, "请在计划执行日 09:30 至 09:45（上海时间）确认模拟成交")
    payload = json.loads(plan["payload"])
    check_revision(payload, body.get("revision"))
    orders, cancelled = journal.reviewed_orders(store.db, plan_id, payload["orders"])
    if not orders and cancelled:
        raise HTTPException(409, "当前计划的委托均已撤回")
    try:
        matching = matching_mode(body.get("matching", "open"))
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
    paused = account_controls.paused_by(store.db, client, account)
    executable_orders = [order for order in orders if not paused or order["side"] == "sell"]
    order_symbols = {row["symbol"] for row in executable_orders}
    extra, references = set(), {}
    rules = config.get("definition", {}).get("spec", {}).get("rules", RULES)
    if has_exposure_limit(rules) and any(order["side"] == "buy" for order in executable_orders):
        extra = store.held_symbols(client, account) - order_symbols
        references = await holding_closes(request.app.state, extra - payload.get("risk_closes", {}).keys(), plan["signal_day"])
    quotes = {}
    symbols = sorted(order_symbols) + sorted(extra)
    for offset in range(0, len(symbols), MAX_SYMBOLS):
        try:
            quotes.update(await fetch_quotes(request.app.state.market.client, set(symbols[offset:offset + MAX_SYMBOLS])))
        except (httpx.HTTPError, ValueError):
            continue
    local_client(request, account, "模拟策略")
    return store.execute(store.owned(client, account, strategy_id), plan_id, quotes, revision=body.get("revision"),
                         preview=preview, references=references, matching=matching)


@router.post("/{strategy_id}/plans/{plan_id}/preview")
async def preview(request: Request, account: str, strategy_id: str, plan_id: str):
    return await match_open(request, account, strategy_id, plan_id, preview=True)


@router.post("/{strategy_id}/plans/{plan_id}/execute")
async def execute(request: Request, account: str, strategy_id: str, plan_id: str):
    return await match_open(request, account, strategy_id, plan_id, preview=False)
