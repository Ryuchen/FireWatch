"""Owner of paper_strategy_plans: every SQL statement against that table lives here."""


def initialize(db):
    db.executescript("""
        CREATE TABLE IF NOT EXISTS paper_strategies (
            id TEXT PRIMARY KEY, client TEXT NOT NULL, account TEXT NOT NULL, run TEXT NOT NULL,
            variant TEXT NOT NULL, label TEXT NOT NULL, version TEXT NOT NULL, config TEXT NOT NULL,
            UNIQUE(client,account,run,variant)
        );
        CREATE TABLE IF NOT EXISTS paper_strategy_plans (
            id TEXT PRIMARY KEY, strategy TEXT NOT NULL REFERENCES paper_strategies ON DELETE CASCADE,
            signal_day TEXT NOT NULL, execution_day TEXT NOT NULL, payload TEXT NOT NULL,
            outcome TEXT, executed_at TEXT
        );
        CREATE UNIQUE INDEX IF NOT EXISTS paper_plan_once ON paper_strategy_plans(strategy,signal_day);
    """)


def strategy_by_id(db, strategy_id):
    return db.execute("SELECT * FROM paper_strategies WHERE id=?", (strategy_id,)).fetchone()


def strategies_for_account(db, client, account):
    return db.execute("SELECT id,run,variant,label,version,config FROM paper_strategies "
                      "WHERE client=? AND account=? ORDER BY rowid DESC", (client, account)).fetchall()


def insert_strategy(db, values):
    return db.execute("INSERT OR IGNORE INTO paper_strategies VALUES (?,?,?,?,?,?,?,?)", values)


def strategy_by_run_variant(db, client, account, run, variant):
    return db.execute("SELECT * FROM paper_strategies WHERE client=? AND account=? AND run=? AND variant=?",
                      (client, account, run, variant)).fetchone()


def owned_strategy(db, strategy, client, account):
    return db.execute("SELECT * FROM paper_strategies WHERE id=? AND client=? AND account=?",
                      (strategy, client, account)).fetchone()


def delete_strategies(db, client, account):
    return db.execute("DELETE FROM paper_strategies WHERE client=? AND account=?", (client, account))


def strategy_ids_for_account(db, client, account):
    return [row[0] for row in db.execute("SELECT id FROM paper_strategies WHERE client=? AND account=?",
                                         (client, account))]


def strategy_for_plan(db, plan_id):
    return db.execute("SELECT strategy FROM paper_strategy_plans WHERE id=?", (plan_id,)).fetchone()[0]


def latest_signal_day(db, strategy):
    return db.execute("SELECT MAX(signal_day) FROM paper_strategy_plans WHERE strategy=?", (strategy,)).fetchone()[0]


def plan_ids_for_account_day(db, client, account, day):
    return [row[0] for row in db.execute("""SELECT p.id FROM paper_strategy_plans p
        JOIN paper_strategies s ON s.id=p.strategy WHERE s.client=? AND s.account=? AND p.execution_day=?""",
                                         (client, account, day))]


def update_plan_payload(db, plan_id, payload_json):
    return db.execute("UPDATE paper_strategy_plans SET payload=? WHERE id=?", (payload_json, plan_id))


def settle_plan(db, plan_id, outcome_json, executed_at, payload_json):
    return db.execute("UPDATE paper_strategy_plans SET outcome=?,executed_at=?,payload=? WHERE id=?",
                      (outcome_json, executed_at, payload_json, plan_id))


def insert_plan(db, plan_id, strategy, signal_day, execution_day, payload_json):
    return db.execute("INSERT INTO paper_strategy_plans(id,strategy,signal_day,execution_day,payload) VALUES(?,?,?,?,?)",
                      (plan_id, strategy, signal_day, execution_day, payload_json))


def plans_by_strategy(db, strategy):
    return db.execute("SELECT * FROM paper_strategy_plans WHERE strategy=? ORDER BY signal_day DESC LIMIT 20",
                      (strategy,))


def plan_by_id(db, plan_id, strategy):
    return db.execute("SELECT * FROM paper_strategy_plans WHERE id=? AND strategy=?", (plan_id, strategy)).fetchone()


def plan_by_day(db, strategy, day):
    return db.execute("SELECT * FROM paper_strategy_plans WHERE strategy=? AND signal_day=?", (strategy, day)).fetchone()


def executed_plans_for_day(db, client, account, day):
    return db.execute("""SELECT p.id,p.payload FROM paper_strategy_plans p
        JOIN paper_strategies s ON s.id=p.strategy WHERE s.client=? AND s.account=? AND p.execution_day=?
        AND p.signal_day < p.execution_day ORDER BY p.id""", (client, account, day))


def pending_plans_for_account(db, client, account, at_date):
    return db.execute("""SELECT p.id,p.execution_day,p.payload FROM paper_strategy_plans p
        JOIN paper_strategies s ON s.id=p.strategy WHERE s.client=? AND s.account=? AND p.outcome IS NULL
        AND p.execution_day>=? ORDER BY p.id""", (client, account, at_date))


def plan_ids_for_strategy(db, strategy):
    return [row[0] for row in db.execute("SELECT id FROM paper_strategy_plans WHERE strategy=?", (strategy,))]


def latest_signal_day_after(db, strategy, day):
    row = db.execute("SELECT MAX(signal_day) FROM paper_strategy_plans WHERE strategy=? AND signal_day>?",
                     (strategy, day)).fetchone()
    return row[0] if row and row[0] is not None else 0


def legacy_plans_with_orders(db):
    return db.execute("""SELECT id,payload,outcome,executed_at FROM paper_strategy_plans p
        WHERE json_array_length(payload,'$.orders')>0""")


def plans_for_performance(db, strategy):
    return db.execute("SELECT id,signal_day,execution_day,payload,outcome FROM paper_strategy_plans "
                      "WHERE strategy=? ORDER BY execution_day", (strategy,))


def plan_ids_with_execution_before(db, strategy, cutoff):
    return [row[0] for row in db.execute("SELECT id FROM paper_strategy_plans WHERE strategy=? AND execution_day<=?",
                                         (strategy, cutoff))]


def plan_execution_days(db, strategy):
    return {row[0]: row[1] for row in db.execute("SELECT id,execution_day FROM paper_strategy_plans WHERE strategy=?",
                                                 (strategy,))}





def plans_for_day(db, strategy_ids, day):
    if not strategy_ids:
        return []
    placeholders = ",".join("?" for _ in strategy_ids)
    return [row[0] for row in db.execute(
        f"SELECT id FROM paper_strategy_plans WHERE strategy IN ({placeholders}) AND execution_day=?",
        (*strategy_ids, day))]
