"""Published, immutable versions of an account's executable A-share research strategy."""

from datetime import datetime
from decimal import Decimal
from math import isfinite
from uuid import UUID
import json

from fastapi import HTTPException

from firewatch_factors import strategy_definition
from firewatch_plan import parse_plan
from firewatch_sources import CN
from firewatch_strategy_risk import EXPOSURES


def delete_definitions(db, client, account):
    return db.execute("DELETE FROM strategy_definitions WHERE client=? AND account=?", (client, account))


RULES = {"positions": 4, "position_pct": 10, "reserve_pct": 60, "lot": 100, "hold_sessions": 3,
         "open_protection_pct": 10, "buy_bps": 2.5, "sell_bps": 2.5, "minimum_commission": 500,
         "transfer_bps": 0.1, "sell_tax_bps": 5, "slippage_bps": 5}
INTEGER_LIMITS = {"positions": (1, 100), "position_pct": (1, 100), "reserve_pct": (0, 100),
                  "hold_sessions": (1, 60), "open_protection_pct": (1, 99),
                  "lot": (100, 100), "minimum_commission": (0, 1000000)}
ENTRY_DAYS = ("daily", "mon", "tue", "wed", "thu", "fri")


def execution_rules(values):
    if not isinstance(values, dict) or values.keys() - RULES.keys() - set(EXPOSURES):
        raise ValueError("成交规则包含未知字段")
    rules = {**RULES, **values}
    for key, value in rules.items():
        if key in INTEGER_LIMITS:
            low, high = INTEGER_LIMITS[key]
            if type(value) is not int or not low <= value <= high:
                raise ValueError(f"{key} 须为 {low} 至 {high} 的整数")
        elif key in EXPOSURES:
            if (type(value) not in (int, float) or not 0 <= value <= 100
                    or Decimal(str(value)) * 100 % 1):
                raise ValueError("敞口上限须为 0 至 100 的百分比，最多保留两位小数")
            rules[key] = int(value) if int(value) == value else value
        else:
            if type(value) not in (int, float) or not 0 <= value <= 10000 or not isfinite(value):
                raise ValueError(f"{key} 须在 0 至 10000 基点之间")
            rules[key] = int(value) if int(value) == value else value
    for side in ("buy", "sell"):
        rates = rules[side + "_bps"] + rules["slippage_bps"] + rules["transfer_bps"]
        if rates + (rules["sell_tax_bps"] if side == "sell" else 0) >= 10000:
            raise ValueError("单边合计费率与滑点须低于成交金额的 100%")
    return rules


def strategy_spec(body):
    if not isinstance(body, dict) or body.keys() - {"rules", "plan", "variant", "require_complete_ranking", "entry_day", "strategy"}:
        raise ValueError("策略版本设置无效")
    variant = body.get("variant", "top")
    strict = body.get("require_complete_ranking", False)
    day = body.get("entry_day", "daily")
    if variant not in ("all", "top") or type(strict) is not bool or day not in ENTRY_DAYS:
        raise ValueError("请选择有效的入场日与排名规则")
    if strict and variant != "top":
        raise ValueError("完整成分排名仅用于同日第一名规则")
    return {"variant": variant, "require_complete_ranking": strict, "entry_day": day,
            "plan": parse_plan(body.get("plan")), "rules": execution_rules(body.get("rules", {})),
            "strategy": strategy_definition(body.get("strategy"))}


def source_reference(value, symbols_for):
    if value is None:
        return None
    fields = ("kind", "thread_id", "turn_id", "title", "symbols", "completed_at")
    if not isinstance(value, dict) or value.keys() - set(fields) or value.get("kind") not in ("conversation", "report"):
        raise ValueError("研究来源格式无效")
    for key, limit in (("thread_id", 100), ("turn_id", 100), ("title", 200)):
        if not isinstance(value.get(key), str) or not 1 <= len(value[key].strip()) <= limit:
            raise ValueError("请选择具体的研究记录")
    source = {key: value[key].strip() for key in fields[:4]}
    source["symbols"] = symbols_for(value.get("symbols"))
    if value.get("completed_at") is not None:
        stamp = value["completed_at"]
        if not isinstance(stamp, str) or len(stamp) > 40 or datetime.fromisoformat(stamp).utcoffset() is None:
            raise ValueError("研究完成时间须包含时区")
        source["completed_at"] = datetime.fromisoformat(stamp).astimezone(CN).isoformat()
    return source


def definition_id(value):
    if not isinstance(value, str) or len(value) != 36 or str(UUID(value)) != value:
        raise ValueError("策略标识无效")
    return value


class StrategyDefinitions:
    def __init__(self, db):
        self.db = db
        db.execute("""CREATE TABLE IF NOT EXISTS strategy_definitions (
            client TEXT NOT NULL, account TEXT NOT NULL, id TEXT NOT NULL, revision INTEGER NOT NULL,
            document TEXT NOT NULL, PRIMARY KEY(client,account,id,revision))""")

    def list(self, client, account):
        return [json.loads(row[0]) for row in self.db.execute(
            "SELECT document FROM strategy_definitions WHERE client=? AND account=? ORDER BY rowid DESC",
            (client, account))]

    def get(self, client, account, ref):
        if (not isinstance(ref, dict) or set(ref) != {"id", "revision"}
                or type(ref["revision"]) is not int or not 1 <= ref["revision"] <= 2**31):
            raise ValueError("请选择已保存的策略版本")
        row = self.db.execute("SELECT document FROM strategy_definitions WHERE client=? AND account=? AND id=? AND revision=?",
                              (client, account, definition_id(ref["id"]), ref["revision"])).fetchone()
        if row is None:
            raise HTTPException(404, "找不到该账户的策略版本")
        return json.loads(row[0])

    def publish(self, client, account, body, symbols_for):
        key = definition_id(body.get("id"))
        base, name = body.get("base_revision"), body.get("name")
        if type(base) is not int or not 0 <= base < 2**31 or not isinstance(name, str) or not 1 <= len(name.strip()) <= 80:
            raise ValueError("请填写 1 至 80 字的策略名称并指定起始版本")
        spec = strategy_spec(body.get("spec"))
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            previous = self.get(client, account, {"id": key, "revision": base}) if base else None
            source = source_reference(body.get("source"), symbols_for) if not previous else previous["source"]
            if previous and "source" in body and body["source"] != source:
                raise ValueError("后续版本须沿用该策略的原始研究来源")
            draft = {"name": name.strip(), "spec": spec, "source": source}
            current = self.db.execute("SELECT document FROM strategy_definitions WHERE client=? AND account=? AND id=? "
                                      "ORDER BY revision DESC LIMIT 1", (client, account, key)).fetchone()
            if current:
                current = json.loads(current[0])
                if current["revision"] in (base, base + 1) and all(current[k] == v for k, v in draft.items()):
                    return current
                if current["revision"] != base:
                    raise HTTPException(409, "此策略已有更新版本，请刷新后查看差异")
            result = {**draft, "id": key, "revision": base + 1, "created": datetime.now(CN).isoformat()}
            self.db.execute("INSERT INTO strategy_definitions VALUES(?,?,?,?,?)",
                            (client, account, key, base + 1, json.dumps(result, ensure_ascii=False, allow_nan=False)))
            return result
