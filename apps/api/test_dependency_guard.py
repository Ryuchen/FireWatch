"""Dependency guard tests: the real backend passes, and every violation class is caught."""

import importlib.util
import tempfile
import unittest
from pathlib import Path

GUARD_PATH = Path(__file__).resolve().parents[2] / "scripts" / "dependency_guard.py"
API_DIR = Path(__file__).resolve().parent


def load_guard():
    spec = importlib.util.spec_from_file_location("dependency_guard", GUARD_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


guard = load_guard()


class RealRepoTest(unittest.TestCase):
    def test_real_backend_is_clean(self):
        self.assertEqual(guard.check(API_DIR), [])

    def test_tier0_members_exist(self):
        names = {path.stem for path in guard.production_files(API_DIR)}
        self.assertTrue(guard.TIER0 <= names, sorted(guard.TIER0 - names))


class FixtureTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.api = Path(tmp.name)
        (self.api / "firewatch_sources.py").write_text('"""S."""\n', encoding="utf-8")

    def write(self, name, text):
        (self.api / name).write_text(text, encoding="utf-8")

    def test_two_module_cycle_detected(self):
        self.write("a.py", '"""A."""\nimport b\n')
        self.write("b.py", '"""B."""\nimport a\n')
        violations = guard.check(self.api)
        self.assertTrue(any("import cycle" in v for v in violations), violations)

    def test_self_import_detected(self):
        self.write("a.py", '"""A."""\nimport a\n')
        violations = guard.check(self.api)
        self.assertTrue(any("import cycle" in v for v in violations), violations)

    def test_tier0_purity_enforced(self):
        self.write("firewatch_config.py", '"""C."""\nimport firewatch_market\n')
        self.write("firewatch_market.py", '"""M."""\n')
        violations = guard.check(self.api)
        self.assertTrue(any("tier-0" in v and "firewatch_market" in v for v in violations), violations)

    def test_tier0_internal_import_allowed(self):
        self.write("firewatch_config.py", '"""C."""\nimport firewatch_sources\n')
        self.assertEqual([v for v in guard.check(self.api) if "tier-0" in v], [])

    def test_missing_docstring_detected(self):
        self.write("firewatch_market.py", "import firewatch_sources\n")
        violations = guard.check(self.api)
        self.assertTrue(any("docstring" in v for v in violations), violations)

    def test_production_importing_test_detected(self):
        self.write("firewatch_market.py", '"""M."""\nimport test_helpers\n')
        violations = guard.check(self.api)
        self.assertTrue(any("test module" in v for v in violations), violations)

    def test_clean_fixture_passes(self):
        self.write("firewatch_market.py", '"""M."""\nfrom firewatch_sources import market_for\n')
        self.assertEqual(guard.check(self.api), [])


if __name__ == "__main__":
    unittest.main()
