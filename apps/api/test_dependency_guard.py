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


class SubPackageTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.api = Path(tmp.name)
        (self.api / "firewatch_sources.py").write_text('"""S."""\n', encoding="utf-8")
        (self.api / "pkg").mkdir()

    def write(self, name, text):
        (self.api / name).write_text(text, encoding="utf-8")

    def test_subpackage_cycle_detected(self):
        self.write("pkg/a.py", '"""A."""\nimport pkg.b\n')
        self.write("pkg/b.py", '"""B."""\nimport pkg.a\n')
        violations = guard.check(self.api)
        self.assertTrue(any("pkg.a -> pkg.b" in v for v in violations), violations)

    def test_subpackage_relative_import_cycle_detected(self):
        self.write("pkg/a.py", '"""A."""\nfrom . import b\n')
        self.write("pkg/b.py", '"""B."""\nfrom .a import x\n')
        violations = guard.check(self.api)
        self.assertTrue(any("pkg.a -> pkg.b" in v for v in violations), violations)

    def test_subpackage_parent_relative_import_resolves_to_top_level(self):
        self.write("a.py", '"""A."""\nimport pkg.b\n')
        self.write("pkg/b.py", '"""B."""\nfrom ..a import x\n')
        violations = guard.check(self.api)
        self.assertTrue(any("a -> pkg.b" in v for v in violations), violations)

    def test_subpackage_absolute_import_cycle_detected(self):
        self.write("a.py", '"""A."""\nimport pkg.b\n')
        self.write("pkg/b.py", '"""B."""\nimport a\n')
        violations = guard.check(self.api)
        self.assertTrue(any("a -> pkg.b" in v for v in violations), violations)

    def test_subpackage_missing_docstring_detected(self):
        self.write("pkg/a.py", "import firewatch_sources\n")
        violations = guard.check(self.api)
        self.assertTrue(any("pkg.a: missing module docstring" in v for v in violations), violations)

    def test_tier0_importing_subpackage_detected(self):
        self.write("firewatch_config.py", '"""C."""\nimport pkg.market\n')
        self.write("pkg/market.py", '"""M."""\n')
        violations = guard.check(self.api)
        self.assertTrue(any("tier-0 module firewatch_config imports outside tier 0: pkg.market" in v for v in violations), violations)

    def test_vendor_directory_ignored(self):
        (self.api / "vendor").mkdir()
        self.write("vendor/kronos_model.py", "import test_helpers\n")
        self.write("vendor/broken.py", "import vendor.kronos_model\n")
        violations = guard.check(self.api)
        self.assertEqual(violations, [])

    def test_hidden_and_pycache_directories_ignored(self):
        (self.api / ".cache").mkdir()
        (self.api / "__pycache__").mkdir()
        self.write(".cache/leak.py", "import firewatch_sources\n")
        self.write("__pycache__/leak.py", "import firewatch_sources\n")
        self.assertEqual(guard.check(self.api), [])

    def test_top_level_and_subpackage_mixed_clean(self):
        self.write("a.py", '"""A."""\nfrom pkg.b import helper\n')
        self.write("pkg/b.py", '"""B."""\nfrom firewatch_sources import market_for\n')
        self.assertEqual(guard.check(self.api), [])

    def test_subpackage_test_import_detected(self):
        self.write("pkg/a.py", '"""A."""\nimport test_helpers\n')
        violations = guard.check(self.api)
        self.assertTrue(any("pkg.a: production module imports test module(s): test_helpers" in v for v in violations), violations)


if __name__ == "__main__":
    unittest.main()
