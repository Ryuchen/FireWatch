"""Config SSOT contract: every env reader's default, override, and edge case."""

import os
import unittest
from pathlib import Path
from unittest.mock import patch

import firewatch_config as config


class DataDirTest(unittest.TestCase):
    def test_default_is_repo_data(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertEqual(config.data_dir(), config.ROOT / "data")

    def test_env_override(self):
        with patch.dict(os.environ, {"FIREWATCH_DATA_DIR": "/tmp/fw-data"}):
            self.assertEqual(config.data_dir(), Path("/tmp/fw-data"))

    def test_blank_env_falls_back_to_default(self):
        with patch.dict(os.environ, {"FIREWATCH_DATA_DIR": "   "}):
            self.assertEqual(config.data_dir(), config.ROOT / "data")

    def test_tracking_db_follows_data_dir(self):
        with patch.dict(os.environ, {"FIREWATCH_DATA_DIR": "/tmp/fw-data"}, clear=True):
            self.assertEqual(config.tracking_db(), "/tmp/fw-data/tracking.sqlite3")

    def test_explicit_tracking_db_wins_over_data_dir(self):
        with patch.dict(os.environ, {"FIREWATCH_DATA_DIR": "/tmp/fw-data", "FIREWATCH_TRACKING_DB": "/x/t.sqlite3"}):
            self.assertEqual(config.tracking_db(), "/x/t.sqlite3")

    def test_memory_tracking_unchanged(self):
        with patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:"}):
            self.assertEqual(config.tracking_db(), ":memory:")

    def test_model_config_follows_data_dir(self):
        with patch.dict(os.environ, {"FIREWATCH_DATA_DIR": "/tmp/fw-data"}, clear=True):
            self.assertEqual(config.model_config("/tmp/fw-data/tracking.sqlite3"), "/tmp/fw-data/model-settings.json")

    def test_explicit_model_config_wins_over_data_dir(self):
        with patch.dict(os.environ, {"FIREWATCH_DATA_DIR": "/tmp/fw-data", "FIREWATCH_MODEL_CONFIG": "/z/m.json"}):
            self.assertEqual(config.model_config("/tmp/fw-data/tracking.sqlite3"), "/z/m.json")


class TrackingDbTest(unittest.TestCase):
    def test_default_layout(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertTrue(config.tracking_db().endswith("data/tracking.sqlite3"))

    def test_memory_and_override(self):
        with patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:"}):
            self.assertEqual(config.tracking_db(), ":memory:")


class DerivedPathTest(unittest.TestCase):
    def test_market_db_follows_tracking(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertEqual(config.market_db("/x/data/tracking.sqlite3"), "/x/data/market.sqlite3")

    def test_market_db_memory(self):
        self.assertIsNone(config.market_db(":memory:"))

    def test_market_db_override(self):
        with patch.dict(os.environ, {"FIREWATCH_MARKET_DB": "/y/m.sqlite3"}):
            self.assertEqual(config.market_db(":memory:"), "/y/m.sqlite3")

    def test_model_config_follows_tracking(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertTrue(config.model_config("/x/data/tracking.sqlite3").endswith("data/model-settings.json"))

    def test_model_config_memory(self):
        self.assertIsNone(config.model_config(":memory:"))

    def test_model_config_override(self):
        with patch.dict(os.environ, {"FIREWATCH_MODEL_CONFIG": "/z/m.json"}):
            self.assertEqual(config.model_config(":memory:"), "/z/m.json")


class FlagTest(unittest.TestCase):
    def test_catalog_auto(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertTrue(config.catalog_auto("/x/data/tracking.sqlite3"))
            self.assertFalse(config.catalog_auto(":memory:"))
        with patch.dict(os.environ, {"FIREWATCH_CATALOG_AUTO": "0"}):
            self.assertFalse(config.catalog_auto("/x/data/tracking.sqlite3"))

    def test_trust_proxy(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertFalse(config.trust_proxy())
        with patch.dict(os.environ, {"FIREWATCH_TRUST_PROXY": "1"}):
            self.assertTrue(config.trust_proxy())
        with patch.dict(os.environ, {"FIREWATCH_TRUST_PROXY": "0"}):
            self.assertFalse(config.trust_proxy())

    def test_research_proxy(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertIsNone(config.research_proxy())
        with patch.dict(os.environ, {"FIREWATCH_RESEARCH_PROXY": ""}):
            self.assertIsNone(config.research_proxy())
        with patch.dict(os.environ, {"FIREWATCH_RESEARCH_PROXY": "http://p:3128"}):
            self.assertEqual(config.research_proxy(), "http://p:3128")


class BreakerTuningTest(unittest.TestCase):
    def test_defaults(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertEqual(config.breaker_threshold(), 3)
            self.assertEqual(config.breaker_cooldown(), 300.0)

    def test_overrides(self):
        with patch.dict(os.environ, {"FIREWATCH_BREAKER_THRESHOLD": "7", "FIREWATCH_BREAKER_COOLDOWN": "12.5"}):
            self.assertEqual(config.breaker_threshold(), 7)
            self.assertEqual(config.breaker_cooldown(), 12.5)


class ProviderPriorityTest(unittest.TestCase):
    def test_unset_and_parsing(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertEqual(config.provider_priority("tencent"), 0)
        with patch.dict(os.environ, {"FIREWATCH_PRIORITY_TENCENT": "5"}):
            self.assertEqual(config.provider_priority("tencent"), 5)
        with patch.dict(os.environ, {"FIREWATCH_PRIORITY_SINA": "-1"}):
            self.assertEqual(config.provider_priority("sina"), -1)

    def test_unparsable_counts_as_zero(self):
        with patch.dict(os.environ, {"FIREWATCH_PRIORITY_YAHOO": "abc"}):
            self.assertEqual(config.provider_priority("yahoo"), 0)

    def test_provider_name_is_case_insensitive(self):
        with patch.dict(os.environ, {"FIREWATCH_PRIORITY_TENCENT": "2"}):
            self.assertEqual(config.provider_priority("Tencent"), 2)


class OpenAiTest(unittest.TestCase):
    def test_key_trimmed_and_default_model(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertEqual(config.openai_api_key(), "")
            self.assertEqual(config.openai_model(), "gpt-4.1-mini")
        with patch.dict(os.environ, {"OPENAI_API_KEY": "  k  ", "OPENAI_MODEL": "m1"}):
            self.assertEqual(config.openai_api_key(), "k")
            self.assertEqual(config.openai_model(), "m1")


if __name__ == "__main__":
    unittest.main()
