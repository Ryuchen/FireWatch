"""Tests for the optional Kronos foundation-model forecast adapter."""

import unittest
from datetime import datetime, timezone
from unittest.mock import patch

import firewatch_kronos as kronos_adapter


class _FakeSeries:
    def __init__(self, values, name=None):
        self._values = list(values)
        self.name = name

    def __iter__(self):
        return iter(self._values)

    def __getitem__(self, idx):
        return self._values[idx]

    @property
    def values(self):
        return self._values

    def diff(self):
        return _FakeSeries([None] + [self._values[i] - self._values[i - 1]
                                      for i in range(1, len(self._values))])

    def dropna(self):
        return _FakeSeries([v for v in self._values if v is not None])

    @property
    def iloc(self):
        return self

    @property
    def empty(self):
        return len(self._values) == 0

    def any(self):
        return any(v for v in self._values)


class _FakeDataFrame:
    def __init__(self, rows, columns=None):
        self._rows = list(rows)
        self.columns = columns or (list(self._rows[0].keys()) if self._rows else [])

    def __len__(self):
        return len(self._rows)

    def __getitem__(self, key):
        if isinstance(key, list):
            return _FakeDataFrame([{k: r[k] for k in key} for r in self._rows], columns=key)
        return _FakeSeries([r[key] for r in self._rows], name=key)

    def sort_values(self, _by):
        return self

    def reset_index(self, drop=False):
        return self

    @property
    def values(self):
        return [[r[c] for c in self.columns] for r in self._rows]

    @property
    def loc(self):
        return _FakeLoc(self)

    @property
    def iloc(self):
        return _FakeIloc(self)

    def isnull(self):
        return _FakeDataFrame([{c: r[c] is None for c in self.columns} for r in self._rows],
                              columns=self.columns)

    def any(self):
        return _FakeSeries([any(r[c] for c in self.columns) for r in self._rows])

    def all(self):
        return _FakeSeries([all(r[c] for c in self.columns) for r in self._rows])

    def iterrows(self):
        for row in self._rows:
            yield row.get("timestamps"), row


class _FakeLoc:
    def __init__(self, df):
        self._df = df

    def __getitem__(self, key):
        if isinstance(key, tuple):
            row_key, col_key = key
        else:
            row_key, col_key = key, self._df.columns
        if isinstance(row_key, slice):
            stop = row_key.stop + 1 if row_key.stop is not None else len(self._df._rows)
        else:
            stop = row_key + 1
        rows = self._df._rows[:stop]
        if isinstance(col_key, list):
            return _FakeDataFrame([{k: r[k] for k in col_key} for r in rows], columns=col_key)
        return _FakeSeries([r[col_key] for r in rows], name=col_key)


class _FakeIloc:
    def __init__(self, df):
        self._df = df

    def __getitem__(self, key):
        stop = key.stop if isinstance(key, slice) else key + 1
        return _FakeDataFrame(self._df._rows[:stop], columns=self._df.columns)


class _FakePandas:
    DataFrame = _FakeDataFrame
    Series = _FakeSeries


class _FakePredictor:
    def __init__(self, model, tokenizer, device=None, max_context=512, clip=5):
        self.model = model
        self.tokenizer = tokenizer
        self.max_context = max_context

    def predict(self, **kwargs):
        y_timestamp = kwargs["y_timestamp"]
        return _FakeDataFrame([
            {"open": 101.0, "high": 102.0, "low": 100.0, "close": 101.5,
             "volume": 1500.0, "amount": 152250.0, "timestamps": ts}
            for ts in y_timestamp
        ], columns=["open", "high", "low", "close", "volume", "amount", "timestamps"])


class _FakeTokenizer:
    @classmethod
    def from_pretrained(cls, _model_id):
        return cls()


class _FakeModel:
    @classmethod
    def from_pretrained(cls, _model_id):
        return cls()


class TestKronosImport(unittest.TestCase):

    def test_kronos_not_available_raises(self):
        bars = [
            {"time": "2026-12-01T00:00:00+00:00", "open": 100, "high": 101, "low": 99,
             "close": 100, "volume": 1000},
            {"time": "2026-12-02T00:00:00+00:00", "open": 100, "high": 101, "low": 99,
             "close": 101, "volume": 1000},
            {"time": "2026-12-03T00:00:00+00:00", "open": 101, "high": 102, "low": 100,
             "close": 102, "volume": 1000},
        ]
        with patch.object(kronos_adapter, "_import_kronos", side_effect=RuntimeError("nope")):
            with self.assertRaises(RuntimeError):
                kronos_adapter.kronos_forecast(bars, 1)


class TestKronosForecast(unittest.TestCase):

    def _fake_imports(self):
        return patch.object(kronos_adapter, "_import_kronos",
                            return_value=(_FakeModel, _FakeTokenizer, _FakePredictor)), \
               patch.object(kronos_adapter, "_import_pandas", return_value=_FakePandas())

    def test_happy_path(self):
        bars = [
            {"time": "2026-12-01T00:00:00+00:00", "open": 100, "high": 101, "low": 99,
             "close": 100, "volume": 1000},
            {"time": "2026-12-02T00:00:00+00:00", "open": 100, "high": 101, "low": 99,
             "close": 101, "volume": 1000},
            {"time": "2026-12-03T00:00:00+00:00", "open": 101, "high": 102, "low": 100,
             "close": 102, "volume": 1000},
        ]
        with self._fake_imports()[0], self._fake_imports()[1]:
            result = kronos_adapter.kronos_forecast(bars, pred_len=1)
        self.assertEqual(len(result), 1)
        self.assertEqual(result[0]["close"], 101.5)
        self.assertEqual(result[0]["source"], "kronos")

    def test_too_few_bars(self):
        with self.assertRaises(ValueError):
            kronos_adapter.kronos_forecast([], 1)

    def test_invalid_pred_len(self):
        with self.assertRaises(ValueError):
            kronos_adapter.kronos_forecast([{"time": "..."}], 0)


class TestKronosToDataFrame(unittest.TestCase):

    def test_conversion(self):
        bars = [
            {"time": "2026-12-01T00:00:00+00:00", "open": 100, "high": 101, "low": 99,
             "close": 100, "volume": 1000},
        ]
        with patch.object(kronos_adapter, "_import_pandas", return_value=_FakePandas()):
            df = kronos_adapter._to_dataframe(bars)
        self.assertEqual(len(df), 1)
        self.assertEqual(df["close"][0], 100)


if __name__ == "__main__":
    unittest.main()
