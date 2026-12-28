CREATE TABLE market_snapshots (
  symbol TEXT NOT NULL, kind TEXT NOT NULL, payload TEXT NOT NULL, saved_at TEXT NOT NULL,
  PRIMARY KEY (symbol, kind)
);
CREATE TABLE bars (
  symbol TEXT NOT NULL, basis TEXT NOT NULL, ts TEXT NOT NULL,
  open REAL NOT NULL, high REAL NOT NULL, low REAL NOT NULL, close REAL NOT NULL,
  volume REAL NOT NULL, amount REAL, provider TEXT NOT NULL,
  PRIMARY KEY (symbol, basis, ts)
);
CREATE TABLE bar_coverage (
  symbol TEXT NOT NULL, basis TEXT NOT NULL, first_ts TEXT, last_ts TEXT,
  rows INTEGER NOT NULL, provider TEXT, synced_at TEXT,
  PRIMARY KEY (symbol, basis)
);
CREATE TABLE adj_factors (
  symbol TEXT NOT NULL, ts TEXT NOT NULL, factor REAL NOT NULL, provider TEXT,
  PRIMARY KEY (symbol, ts)
);
CREATE TABLE feed_health (
  provider TEXT PRIMARY KEY, ok INTEGER NOT NULL, errors INTEGER NOT NULL DEFAULT 0,
  last_ok TEXT, last_error TEXT
);
CREATE TABLE feed_agreement (
  symbol TEXT PRIMARY KEY, primary_provider TEXT, secondary_provider TEXT,
  diff_pct REAL, state TEXT NOT NULL, checked_at TEXT NOT NULL
);
