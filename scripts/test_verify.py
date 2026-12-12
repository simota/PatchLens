import importlib.util
from pathlib import Path
import sys
import unittest

SPEC = importlib.util.spec_from_file_location("verify", Path(__file__).resolve().parent / "verify.py")
verify = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(verify)
CHECKS = {check.name: check for check in verify.CHECKS}


class SelectionTests(unittest.TestCase):
    def selected(self, *changed):
        return {name for name, check in CHECKS.items() if check.affected(list(changed))}

    def test_every_check_names_an_existing_make_target(self):
        makefile = (verify.ROOT / "Makefile").read_text(encoding="utf-8")
        for check in verify.CHECKS:
            self.assertRegex(makefile, rf"(?m)^{check.target}:", check.name)

    def test_swift_change_selects_portable_and_macos_suites(self):
        selected = self.selected("PatchLens/Services/JSONRenderer.swift")
        self.assertTrue({"portable-swift", "macos-xctest", "macos-cli-contract", "architecture", "schemas"} <= selected)

    def test_validator_change_selects_python_suites_but_not_swift(self):
        selected = self.selected("scripts/validate_export.py")
        self.assertTrue({"export-validation", "review", "schemas"} <= selected)
        self.assertFalse({"portable-swift", "macos-xctest"} & selected)

    def test_any_change_runs_repository_wide_checks(self):
        self.assertTrue({"references", "repo-contracts", "hygiene"} <= self.selected("docs/README.md"))


class ExcerptTests(unittest.TestCase):
    def test_excerpt_keeps_file_line_diagnostics_and_failure_lines(self):
        log = "\n".join(["noise"] * 50 + ["docs/a.md:3: path 'x' — missing", "CHECK: FAILED (1)"])
        shown = verify.excerpt(log)
        self.assertIn("docs/a.md:3: path 'x' — missing", shown)
        # 2 lines of context before the first hit, not the whole preceding log
        self.assertEqual(shown.count("noise"), 2)

    def test_excerpt_reports_omitted_lines(self):
        log = "\n".join(f"f.py:{i}: error" for i in range(100))
        shown = verify.excerpt(log, limit=10)
        self.assertEqual(len(shown), 11)
        self.assertIn("more matching lines", shown[-1])

    def test_excerpt_without_markers_shows_the_tail(self):
        shown = verify.excerpt("\n".join(str(i) for i in range(100)), limit=5)
        self.assertEqual(shown, ["95", "96", "97", "98", "99"])


if __name__ == "__main__":
    sys.exit(unittest.main())
