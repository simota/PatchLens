import contextlib
import importlib.util
import io
from pathlib import Path
import sys
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location(
    "check_references", Path(__file__).resolve().parent / "check_references.py"
)
check_references = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(check_references)

CLEAN = {
    "Makefile": "verify: ## run\n\ttrue\n",
    "docs/spec/07_annotation_model.md": "# 07\n\n## R-9 rule\n",
    "PatchLens/Models/Annotation.swift": "/// ID 規則（docs/spec/07）。`Geometry.swift` を参照。R-9 を満たす。\nstruct A {}\n",
    "PatchLens/Models/Geometry.swift": "struct G {}\n",
    "README.md": "Run `make verify`. See docs/spec/07_annotation_model.md and site/sample parity.\n",
}


class ReferencesCheckTests(unittest.TestCase):
    def run_check(self, extra=None):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            files = dict(CLEAN, **(extra or {}))
            for rel, text in files.items():
                path = root / rel
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text, encoding="utf-8")
            return check_references.check(root, files=list(files))

    def test_clean_tree_passes(self):
        self.assertEqual(self.run_check(), [])

    def assert_single_problem(self, text, kind, token):
        problems = self.run_check({"PatchLens/Views/V.swift": text})
        self.assertEqual(len(problems), 1, problems)
        self.assertIn(f"{kind} {token!r}", problems[0])
        self.assertTrue(problems[0].startswith("PatchLens/Views/V.swift:1:"), problems[0])

    def test_missing_spec_number_fails(self):
        self.assert_single_problem("// see docs/spec/10\n", "spec", "spec/10")

    def test_missing_spec_in_slash_list_fails(self):
        self.assert_single_problem("// docs/spec/07/12\n", "spec", "spec/12")

    def test_missing_path_fails(self):
        self.assert_single_problem("// docs/implementation/plan.md の順序\n", "path", "docs/implementation/plan.md")

    def test_missing_root_file_fails(self):
        self.assert_single_problem("// ID 同期保証（CLAUDE.md）\n", "file", "CLAUDE.md")

    def test_missing_swift_file_fails(self):
        self.assert_single_problem("// see `Gone+Old.swift`\n", "swift-file", "Gone+Old.swift")

    def test_missing_make_target_fails(self):
        problems = self.run_check({"CONTRIBUTING.md": "Run `make tests` first.\n"})
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("make-target 'tests'", problems[0])

    def test_english_prose_make_is_not_a_target(self):
        self.assertEqual(self.run_check({"PatchLens/Views/V.swift": "// make the badge smaller\n"}), [])

    def test_undefined_label_fails_and_defined_label_passes(self):
        self.assert_single_problem("// UX-4: toast\n", "label", "UX-4")
        self.assertEqual(self.run_check({"PatchLens/Views/V.swift": "// R-9 rule\n"}), [])

    def test_label_in_code_string_is_data(self):
        self.assertEqual(self.run_check({"PatchLens/Views/V.swift": 'let ids = ["M-4"]\n'}), [])

    def test_phase_label_fails(self):
        self.assert_single_problem("/// Verify パネル（フェーズ5）\n", "label", "フェーズ5")

    def test_generated_and_xcode_test_ids_are_allowed(self):
        text = "# fixtures/verify/x.json build/verify/result.json PatchLensTests/SampleTests/testA\n"
        self.assertEqual(self.run_check({"docs/notes.md": text}), [])

    def test_main_reports_status_line(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "README.md").write_text("see docs/spec/99\n", encoding="utf-8")
            stderr = io.StringIO()
            with contextlib.redirect_stderr(stderr):
                code = check_references.main(["check_references.py", str(root)])
        self.assertEqual(code, 1)
        self.assertIn("REFERENCES_CHECK: FAILED (1)", stderr.getvalue())


if __name__ == "__main__":
    sys.exit(unittest.main())
