"""共有範囲検査の実CLI・ファイル境界・既存flagとの統合を検証する。"""

from contextlib import redirect_stderr, redirect_stdout
import errno
import hashlib
import io
import itertools
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import inventory_validation
from test_export_validation import correspondence, export_documents, static_png
from validate_export import SafeArgumentParser, Validator, main, validate_batch, validate_export


REPOSITORY = Path(__file__).resolve().parents[1]
SCRIPT = REPOSITORY / "scripts/validate_export.py"


class InventoryValidationTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="patchlens-inventory-", dir=Path.cwd())
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.serial = 0

    def bundle(self, mode="single", *, name=None):
        self.serial += 1
        folder = self.root / (name or f"export {self.serial}")
        folder.mkdir()
        manifest, payload = export_documents(mode)
        for filename in ("README.md", "instructions.md"):
            (folder / filename).write_text("Synthetic export fixture.\n", encoding="utf-8")
        (folder / "annotated.png").write_bytes(static_png())
        self.write(folder, manifest, payload)
        return folder, manifest, payload

    def write(self, folder, manifest, payload):
        (folder / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
        (folder / "annotations.json").write_text(json.dumps(payload), encoding="utf-8")

    def add_file(self, folder, manifest, name, *, content=b"synthetic companion"):
        path = folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        manifest["files"].append({"name": name, "role": "optional companion"})

    def check(self, folder, **options):
        return validate_export(folder, check_inventory=True, **options)

    def cli(self, *arguments, script=SCRIPT):
        return subprocess.run([sys.executable, "-B", str(script), *map(str, arguments)],
                              capture_output=True, timeout=30, check=False)

    def snapshot(self, folder):
        return {str(path.relative_to(folder)): hashlib.sha256(path.read_bytes()).hexdigest()
                for path in folder.rglob("*") if path.is_file()}

    def assert_summary(self, report, *, directories=1, entries=5, unlisted=0,
                       warnings=0, errors=0, completed=True, passed=True):
        self.assertEqual(report["inventoryChecks"], dict(
            checkVersion="1.0", completed=completed, passed=passed,
            checkedDirectories=directories, checkedEntries=entries,
            unlistedEntries=unlisted, warningCount=warnings, errorCount=errors))

    def test_all_modes_and_production_export_accept_the_implicit_readme(self):
        folders = [self.bundle(mode)[0] for mode in ("single", "beforeAfter", "variants")]
        folders.append(REPOSITORY / "artifacts/promo/assets/export")
        for folder in folders:
            with self.subTest(folder=folder.name):
                report = self.check(folder, check_images=True, check_instructions=True)
                self.assertTrue(report["valid"], report)
                self.assertEqual(report["issues"], [])
                self.assert_summary(report)
        result = self.cli(*folders, "--json", "--strict", "--check-inventory",
                          "--check-images", "--check-instructions")
        self.assertEqual((result.returncode, result.stderr), (0, b""))
        self.assertEqual(json.loads(result.stdout)["summary"]["policyPassed"], 4)

    def test_unlisted_files_hidden_entries_directories_links_and_fifo_are_not_opened(self):
        folder, _, _ = self.bundle()
        names = ["unlisted.png", ".DS_Store", "human_summary.md", "private-folder", "external-link", "pipe"]
        for name in names[:3]:
            (folder / name).write_bytes(b"unlisted contents must not be read")
        (folder / "private-folder").mkdir()
        (folder / "private-folder/secret.txt").write_text("synthetic private data")
        outside = self.root / "outside.txt"
        outside.write_text("synthetic outside marker")
        (folder / "external-link").symlink_to(outside)
        os.mkfifo(folder / "pipe")
        original_open = os.open

        def guarded_open(path, *args, **kwargs):
            self.assertNotIn(str(path), names + [str(outside), str(folder / "private-folder")])
            return original_open(path, *args, **kwargs)

        with patch("validate_export.os.open", side_effect=guarded_open):
            report = self.check(folder, check_images=True, check_instructions=True)
        self.assertTrue(report["valid"], report)
        self.assert_summary(report, entries=11, unlisted=6, warnings=6, passed=False)
        self.assertEqual([(i["code"], i["path"], i["severity"]) for i in report["issues"]],
                         [("unlisted_entry", name, "warning") for name in sorted(names)])
        self.assertNotIn("private-folder/secret.txt", json.dumps(report))
        result = self.cli(folder, "--check-inventory", "--strict", "--json")
        self.assertEqual((result.returncode, result.stderr), (1, b""))

    def test_optional_outputs_and_explicit_nested_file_parents_are_recognized(self):
        folder, manifest, payload = self.bundle()
        self.add_file(folder, manifest, "human_summary.md")
        self.add_file(folder, manifest, "human_annotated.png", content=static_png())
        self.add_file(folder, manifest, "extra/nested/summary.md")
        self.write(folder, manifest, payload)
        report = self.check(folder, check_images=True)
        self.assertEqual(report["issues"], [])
        self.assert_summary(report, directories=3, entries=10)
        (folder / "extra/private.txt").write_text("synthetic extra")
        report = self.check(folder)
        self.assert_summary(report, directories=3, entries=11, unlisted=1, warnings=1, passed=False)
        self.assertEqual(report["issues"][0]["path"], "extra/private.txt")

    def test_directory_declarations_include_arbitrary_children_in_either_declaration_order(self):
        folder, manifest, payload = self.bundle()
        self.add_file(folder, manifest, "source-images/variant-any-name.png", content=static_png())
        (folder / "source-images/private.txt").write_text("a group declaration cannot identify stale contents")
        declaration = {"name": "source-images/", "role": "original screenshots"}
        for first in (True, False):
            with self.subTest(directory_first=first):
                files = manifest["files"][:]
                files.insert(0 if first else len(files), declaration)
                self.write(folder, {**manifest, "files": files}, payload)
                report = self.check(folder, check_images=True)
                self.assertEqual(report["issues"], [])
                self.assert_summary(report, entries=6)
                self.assertIn("Declared directories include their contents as a group", " ".join(report["limitations"]))

    def test_declared_internal_file_alias_is_not_an_additional_parent_restriction(self):
        folder, manifest, payload = self.bundle()
        self.add_file(folder, manifest, "reference.md")
        (folder / "reference-link.md").symlink_to("reference.md")
        manifest["files"].append({"name": "reference-link.md", "role": "optional alias"})
        self.write(folder, manifest, payload)
        report = self.check(folder)
        self.assertEqual(report["issues"], [])
        self.assert_summary(report, entries=7)

    def test_required_internal_symlink_parent_is_reported_incomplete_without_following(self):
        folder, manifest, payload = self.bundle()
        (folder / "real").mkdir()
        (folder / "real/notes.md").write_text("declared companion")
        (folder / "alias").symlink_to("real", target_is_directory=True)
        manifest["files"].extend([{"name": "real/", "role": "declared group"},
                                  {"name": "alias/notes.md", "role": "declared nested file"}])
        self.write(folder, manifest, payload)
        self.assertTrue(validate_export(folder)["valid"])
        original_open = os.open

        def guarded_open(path, *args, **kwargs):
            self.assertNotEqual(str(path), "alias", "the inventory must not open a symbolic-link parent")
            return original_open(path, *args, **kwargs)

        with patch("validate_export.os.open", side_effect=guarded_open):
            report = self.check(folder)
        self.assertFalse(report["valid"])
        self.assert_summary(report, entries=7, errors=1, completed=False, passed=False)
        self.assertEqual(report["issues"][0]["code"], "inventory_incomplete")
        self.assertEqual(report["issues"][0]["path"], "alias")
        self.assertIn("symbolic link", report["issues"][0]["message"])

    def test_directory_replacement_race_cannot_open_a_new_symlink(self):
        folder, manifest, payload = self.bundle()
        self.add_file(folder, manifest, "nested/notes.md")
        self.write(folder, manifest, payload)
        outside = self.root / "outside-directory"
        outside.mkdir()
        (outside / "secret.txt").write_text("synthetic outside contents")
        original_open = os.open
        original_inspect = inventory_validation.inspect_inventory

        def race_open(path, flags, *args, **kwargs):
            if str(path) == "nested":
                self.assertTrue(flags & os.O_NOFOLLOW)
                (folder / "nested").rename(folder / "previous-nested")
                (folder / "nested").symlink_to(outside, target_is_directory=True)
            return original_open(path, flags, *args, **kwargs)

        def inspect_after_base(*args, **kwargs):
            with patch("inventory_validation.os.open", side_effect=race_open):
                return original_inspect(*args, **kwargs)

        with patch("inventory_validation.inspect_inventory", side_effect=inspect_after_base):
            report = self.check(folder)
        self.assertFalse(report["valid"])
        self.assert_summary(report, entries=6, errors=1, completed=False, passed=False)
        self.assertEqual(report["issues"][0]["path"], "nested")
        self.assertNotIn("secret.txt", json.dumps(report))

    def test_failed_enumeration_does_not_classify_an_arbitrary_partial_subset(self):
        folder, _, _ = self.bundle()

        class FailedEntries:
            def __enter__(self):
                return self

            def __exit__(self, *args):
                return False

            def __iter__(self):
                yield SimpleNamespace(name="unlisted-but-incomplete")
                raise PermissionError(errno.EACCES, "synthetic permission error")

        with patch("inventory_validation.os.scandir", return_value=FailedEntries()):
            report = self.check(folder)
        self.assertFalse(report["valid"])
        self.assert_summary(report, directories=0, entries=0, errors=1, completed=False, passed=False)
        self.assertEqual([i["code"] for i in report["issues"]], ["inventory_incomplete"])

    def test_root_entry_limit_accepts_the_exact_boundary_and_rejects_an_overflow(self):
        folder, _, _ = self.bundle()
        with patch("inventory_validation.MAX_INVENTORY_ENTRIES", 5):
            self.assert_summary(self.check(folder))
            (folder / "extra").write_text("extra")
            report = self.check(folder)
        self.assertFalse(report["valid"])
        self.assert_summary(report, directories=0, entries=0, errors=1, completed=False, passed=False)
        self.assertEqual(report["issues"][0]["code"], "resource_limit")
        self.assertEqual(report["issues"][0]["path"], ".")

    def test_entry_budget_is_shared_across_required_parent_directories(self):
        folder, manifest, payload = self.bundle()
        self.add_file(folder, manifest, "nested/notes.md")
        (folder / "nested/extra.md").write_text("unlisted")
        self.write(folder, manifest, payload)
        with patch("inventory_validation.MAX_INVENTORY_ENTRIES", 7):
            report = self.check(folder)
        self.assert_summary(report, entries=6, errors=1, completed=False, passed=False)
        self.assertEqual(report["issues"][0]["code"], "resource_limit")
        self.assertEqual(report["issues"][0]["path"], "nested")

    def test_declaration_node_budget_is_enforced_before_inventory_enumeration(self):
        folder, manifest, payload = self.bundle()
        self.add_file(folder, manifest, "a/b/c.txt")
        self.write(folder, manifest, payload)
        with patch("inventory_validation.MAX_INVENTORY_ENTRIES", 7), \
                patch("inventory_validation.os.scandir", side_effect=AssertionError("must reject the plan first")):
            report = self.check(folder)
        self.assert_summary(report, directories=0, entries=0, errors=1, completed=False, passed=False)
        self.assertEqual(report["issues"][0]["path"], "manifest.json.files")

    def test_path_depth_boundary_is_enforced_before_building_or_walking_the_plan(self):
        for name, allowed in (("a/b/c.txt", True), ("a/b/c/d.txt", False)):
            with self.subTest(name=name):
                folder, manifest, payload = self.bundle()
                self.add_file(folder, manifest, name)
                self.write(folder, manifest, payload)
                with patch("inventory_validation.MAX_INVENTORY_DEPTH", 3):
                    report = self.check(folder)
                if allowed:
                    self.assert_summary(report, directories=3, entries=8)
                else:
                    self.assert_summary(report, directories=0, entries=0, errors=1, completed=False, passed=False)
                    self.assertEqual(report["issues"][0]["path"], "manifest.json.files")
                    self.assertEqual(report["issues"][0]["code"], "resource_limit")

    def test_diagnostic_limit_keeps_total_unlisted_counts_and_marks_incomplete(self):
        folder, _, _ = self.bundle()
        for number in range(105):
            (folder / f"extra-{number:03}").write_text("unlisted")
        report = self.check(folder)
        self.assertFalse(report["valid"])
        self.assert_summary(report, entries=110, unlisted=105, warnings=105,
                            errors=1, completed=False, passed=False)
        self.assertEqual(len(report["issues"]), 101)
        self.assertTrue(all(i["code"] == "unlisted_entry" for i in report["issues"][:100]))
        self.assertEqual(report["issues"][-1]["code"], "issue_limit")
        self.assertEqual(report["issues"][-1]["severity"], "error")

    def test_diagnostic_budget_accounts_for_earlier_warnings(self):
        folder, manifest, payload = self.bundle("variants")
        payload.pop("variants")
        self.write(folder, manifest, payload)
        for name in ("extra-one", "extra-two"):
            (folder / name).write_text("unlisted")
        with patch("validate_export.MAX_ISSUES", 2):
            report = self.check(folder)
        self.assert_summary(report, entries=7, unlisted=2, warnings=2,
                            errors=1, completed=False, passed=False)
        self.assertEqual([i["code"] for i in report["issues"]],
                         ["legacy_variant_metadata", "unlisted_entry", "issue_limit"])

    def test_existing_json_path_missing_and_requested_png_errors_skip_inventory(self):
        folders = []
        folder, _, _ = self.bundle()
        (folder / "manifest.json").write_text("{")
        folders.append((folder, {}))
        folder, manifest, payload = self.bundle()
        manifest["files"].append({"name": "../outside", "role": "unsafe"})
        self.write(folder, manifest, payload)
        folders.append((folder, {}))
        folder, _, _ = self.bundle()
        (folder / "annotated.png").write_bytes(b"not a PNG")
        folders.append((folder, {"check_images": True}))
        folders.append((self.root / "missing", {}))
        for folder, options in folders:
            with self.subTest(folder=folder.name):
                original = validate_export(folder, **options)
                with patch("inventory_validation.inspect_inventory", side_effect=AssertionError("must be skipped")):
                    report = self.check(folder, **options)
                self.assertFalse(report["valid"])
                self.assertEqual(report["issues"], original["issues"])
                checks = report["inventoryChecks"]
                self.assertFalse(checks["completed"])
                self.assertFalse(checks["passed"])
                self.assertTrue(checks["skipReason"])
                for key in ("checkedDirectories", "checkedEntries", "unlistedEntries", "warningCount", "errorCount"):
                    self.assertEqual(checks[key], 0)

    def test_legacy_warnings_do_not_skip_or_inflate_inventory_counts(self):
        folder, manifest, payload = self.bundle("variants")
        payload.pop("variants")
        self.write(folder, manifest, payload)
        report = self.check(folder)
        self.assertTrue(report["valid"])
        self.assert_summary(report)
        self.assertEqual(report["issues"][0]["code"], "legacy_variant_metadata")

    def test_instruction_and_inventory_findings_are_independent_after_base_validation(self):
        folder, manifest, payload = self.bundle()
        item = correspondence("single")
        item["instruction"] = ""
        payload["correspondences"] = [item]
        self.write(folder, manifest, payload)
        (folder / "extra.txt").write_text("unlisted")
        report = self.check(folder, check_images=True, check_instructions=True)
        self.assertFalse(report["valid"])
        self.assertTrue(report["instructionChecks"]["completed"])
        self.assertEqual(report["instructionChecks"]["errorCount"], 1)
        self.assert_summary(report, entries=6, unlisted=1, warnings=1, passed=False)

    def test_flag_combinations_preserve_valid_severity_policy_and_exit_codes(self):
        folder, _, _ = self.bundle()
        (folder / "extra.txt").write_text("unlisted")
        for images, instructions, strict, as_json in itertools.product((False, True), repeat=4):
            with self.subTest(images=images, instructions=instructions, strict=strict, json=as_json):
                flags = [flag for enabled, flag in ((images, "--check-images"),
                         (instructions, "--check-instructions"), (strict, "--strict"), (as_json, "--json")) if enabled]
                result = self.cli(folder, "--check-inventory", *flags)
                self.assertEqual((result.returncode, result.stderr), (1 if strict else 0, b""))
                if as_json:
                    report = json.loads(result.stdout)
                    self.assertTrue(report["valid"])
                    self.assertEqual(report["issues"][0]["severity"], "warning")
                    self.assert_summary(report, entries=6, unlisted=1, warnings=1, passed=False)
                    self.assertEqual("policy" in report, strict)
                    if strict:
                        self.assertFalse(report["policy"]["passed"])
                else:
                    self.assertIn(b"Inventory checks: ISSUES FOUND", result.stdout)
                    self.assertIn(b"[warning unlisted_entry]", result.stdout)

    def test_batch_retains_order_duplicates_skips_and_strict_summary(self):
        clean, _, _ = self.bundle()
        extra, _, _ = self.bundle("beforeAfter")
        (extra / "extra.txt").write_text("unlisted")
        missing = self.root / "missing"
        folders = [clean, extra, missing, extra, clean]
        result = self.cli(*folders, "--check-inventory", "--check-images", "--check-instructions", "--strict", "--json")
        self.assertEqual((result.returncode, result.stderr), (1, b""))
        batch = json.loads(result.stdout)
        self.assertEqual([item["folder"] for item in batch["results"]], list(map(str, folders)))
        self.assertEqual(batch["results"][1], batch["results"][3])
        self.assertEqual(batch["summary"], dict(total=5, valid=4, invalid=1,
                         withWarnings=2, policyPassed=2, policyFailed=3))
        text = self.cli(*folders, "--check-inventory", "--strict")
        self.assertEqual(text.returncode, 1)
        self.assertIn(b"Inventory checks: NOT RUN", text.stdout)
        self.assertIn(b"Inventory checks: PASS", text.stdout)

    def test_unicode_and_control_character_entry_names_are_escaped_in_cli_output(self):
        folder, _, _ = self.bundle(name="共有画面 with spaces")
        name = "追加\n\x1b[31m\u202e.txt"
        (folder / name).write_text("synthetic unknown file")
        for as_json in (False, True):
            result = self.cli(folder, folder, "--check-inventory", *( ["--json"] if as_json else []))
            self.assertEqual((result.returncode, result.stderr), (0, b""))
            self.assertNotIn(b"\x1b", result.stdout)
            self.assertNotIn("\u202e".encode(), result.stdout)
            if as_json:
                report = json.loads(result.stdout)["results"][0]["report"]
                self.assertEqual(report["issues"][0]["path"], name)

    def test_scandir_order_does_not_change_reports(self):
        folder, _, _ = self.bundle()
        for name in ("z.txt", "a.txt", "é.txt", ".hidden"):
            (folder / name).write_text("unlisted")
        expected = self.check(folder)
        original_scandir = os.scandir

        class ReverseEntries:
            def __init__(self, fd):
                with original_scandir(fd) as entries:
                    self.entries = list(entries)[::-1]

            def __enter__(self):
                return iter(self.entries)

            def __exit__(self, *args):
                return False

        with patch("inventory_validation.os.scandir", side_effect=ReverseEntries):
            actual = self.check(folder)
        self.assertEqual(actual, expected)

    def test_normal_failure_and_repair_are_repeatable_and_read_only(self):
        folder, _, _ = self.bundle()
        extra = folder / "extra.txt"
        extra.write_text("synthetic unlisted file")
        before = self.snapshot(folder)
        flags = ["--check-inventory", "--check-images", "--check-instructions", "--strict", "--json"]
        first = self.cli(folder, *flags)
        self.assertEqual(first.returncode, 1)
        self.assertEqual(first.stdout, self.cli(folder, *flags).stdout)
        self.assertEqual(self.snapshot(folder), before)
        extra.unlink()  # Explicit user repair, never performed by the validator.
        repaired = self.snapshot(folder)
        second = self.cli(folder, *flags)
        self.assertEqual((second.returncode, second.stderr), (0, b""))
        self.assertEqual(second.stdout, self.cli(folder, *flags).stdout)
        self.assertEqual(self.snapshot(folder), repaired)

    def test_complete_skipped_and_incomplete_paths_close_all_opened_descriptors(self):
        good, manifest, payload = self.bundle()
        self.add_file(good, manifest, "nested/notes.md")
        self.write(good, manifest, payload)
        extra, _, _ = self.bundle()
        (extra / "unlisted").write_text("unlisted")
        missing = self.root / "missing"
        opened = []
        original_open, original_dup = os.open, os.dup

        def track_open(*args, **kwargs):
            fd = original_open(*args, **kwargs)
            opened.append(fd)
            return fd

        def track_dup(*args, **kwargs):
            fd = original_dup(*args, **kwargs)
            opened.append(fd)
            return fd

        with patch("validate_export.os.open", side_effect=track_open), \
                patch("validate_export.os.dup", side_effect=track_dup):
            validate_batch(list(map(str, (good, extra, missing))), check_inventory=True, strict=True)
            with patch("inventory_validation.MAX_INVENTORY_ENTRIES", 5):
                self.assertFalse(self.check(extra)["inventoryChecks"]["completed"])
        self.assertTrue(opened)
        for fd in set(opened):
            with self.assertRaises(OSError):
                os.fstat(fd)

    def test_interrupt_during_nested_scan_emits_no_completed_batch_and_closes_descriptors(self):
        good, _, _ = self.bundle()
        interrupted, manifest, payload = self.bundle()
        self.add_file(interrupted, manifest, "nested/notes.md")
        (interrupted / "nested/unlisted.txt").write_text("unlisted")
        self.write(interrupted, manifest, payload)
        before = self.snapshot(self.root)
        original_open, original_issue = os.open, Validator.issue
        opened = []

        def track_open(*args, **kwargs):
            fd = original_open(*args, **kwargs)
            opened.append(fd)
            return fd

        def interrupt_inventory(validator, code, path, message, severity="error"):
            if code == "unlisted_entry":
                raise KeyboardInterrupt
            return original_issue(validator, code, path, message, severity)

        stdout, stderr = io.StringIO(), io.StringIO()
        with patch("validate_export.os.open", side_effect=track_open), \
                patch.object(Validator, "issue", interrupt_inventory), \
                redirect_stdout(stdout), redirect_stderr(stderr):
            exit_code = main([str(good), str(interrupted), "--json", "--check-inventory"])
        self.assertEqual(exit_code, 130)
        self.assertEqual(stdout.getvalue(), "")
        self.assertIn("interrupted", stderr.getvalue())
        self.assertEqual(self.snapshot(self.root), before)
        for fd in set(opened):
            with self.assertRaises(OSError):
                os.fstat(fd)

    def test_without_flag_retains_the_original_report_and_ignores_unlisted_entries(self):
        folder, _, _ = self.bundle()
        (folder / "extra.txt").write_text("unlisted")
        with patch("inventory_validation.inspect_inventory", side_effect=AssertionError("inventory is opt-in")):
            report = validate_export(folder, check_images=True, check_instructions=True)
            explicit = validate_export(folder, check_images=True, check_instructions=True, check_inventory=False)
        self.assertEqual(report, explicit)
        self.assertEqual(report["issues"], [])
        self.assertNotIn("inventoryChecks", report)
        result = self.cli(folder, "--json", "--check-images", "--check-instructions")
        self.assertEqual((result.returncode, result.stderr), (0, b""))
        self.assertEqual(json.loads(result.stdout), report)


class ArgumentDisplaySafetyTests(unittest.TestCase):
    def cli(self, *arguments):
        return subprocess.run([sys.executable, "-B", str(SCRIPT), *map(str, arguments)],
                              capture_output=True, timeout=30, check=False)

    def test_unrecognized_option_controls_are_escaped_without_changing_error_contract(self):
        folder = REPOSITORY / "artifacts/promo/assets/export"
        for value in ("\x01", "\t", "\n", "\r", "\x1b[2J", "\x7f", "\x85", "\x9b", "\u202e", "\u2028"):
            with self.subTest(value=ascii(value)):
                result = self.cli(folder, "--unknown" + value)
                self.assertEqual((result.returncode, result.stdout), (2, b""))
                self.assertIn(b"unrecognized arguments:", result.stderr)
                escaped = value.encode("unicode_escape")
                self.assertIn(b"--unknown" + escaped, result.stderr)
                self.assertNotIn(b"--unknown" + value.encode("utf-8"), result.stderr)

    def test_direct_error_display_handles_nul_and_unpaired_surrogates(self):
        parser = SafeArgumentParser(prog="verify\x1b[2J\udfff")
        stdout, stderr = io.StringIO(), io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr), self.assertRaises(SystemExit) as raised:
            parser.error("bad\0value\ud800")
        self.assertEqual(raised.exception.code, 2)
        self.assertEqual(stdout.getvalue(), "")
        self.assertIn("bad\\x00value\\ud800", stderr.getvalue())
        self.assertIn("verify\\x1b[2J\\udfff", stderr.getvalue())

    def test_prog_controls_are_escaped_in_real_help_and_error_output(self):
        with tempfile.TemporaryDirectory(prefix="patchlens-prog-", dir=Path.cwd()) as temporary:
            alias = Path(temporary) / "検証\x1b[2J\n.py"
            alias.symlink_to(SCRIPT)
            for arguments, code in ((["--help"], 0), (["--unknown"], 2)):
                result = subprocess.run([sys.executable, "-B", str(alias), *arguments],
                                        capture_output=True, timeout=30, check=False)
                self.assertEqual(result.returncode, code)
                output = result.stdout + result.stderr
                self.assertNotIn(b"\x1b", output)
                self.assertIn("検証\\x1b[2J\\n.py".encode(), output)

    def test_normal_unicode_help_and_legacy_unique_option_abbreviations_remain_usable(self):
        folder = REPOSITORY / "artifacts/promo/assets/export"
        complete = self.cli(folder, "--check-instructions", "--json")
        for abbreviation in ("--check-in", "--check-ins", "--check-instr"):
            with self.subTest(abbreviation=abbreviation):
                result = self.cli(folder, abbreviation, "--j")
                self.assertEqual((result.returncode, result.stdout, result.stderr),
                                 (complete.returncode, complete.stdout, complete.stderr))
        ambiguous = self.cli(folder, "--check-i")
        self.assertEqual((ambiguous.returncode, ambiguous.stdout), (2, b""))
        self.assertIn(b"ambiguous option:", ambiguous.stderr)
        help_result = self.cli("--help")
        self.assertEqual((help_result.returncode, help_result.stderr), (0, b""))
        self.assertIn(b"--check-inventory", help_result.stdout)
        self.assertIn("読み取り専用".encode(), help_result.stdout)
        parser = SafeArgumentParser(prog="検証 🧑‍💻.py")
        self.assertEqual(parser.prog, "検証 🧑‍💻.py")

    def test_newline_and_space_in_a_positional_path_are_not_rewritten_before_parsing(self):
        # argparse は空白を含むtokenを、先頭が -- でも位置引数と解釈する。
        # 表示を安全化する変更でこの既存の入力意味を変えない。
        folder = REPOSITORY / "artifacts/promo/assets/export"
        unusual_path = "--missing\npath with spaces"
        result = self.cli(folder, unusual_path, "--json")
        self.assertEqual((result.returncode, result.stderr), (1, b""))
        report = json.loads(result.stdout)
        self.assertEqual(report["results"][1]["folder"], unusual_path)
        self.assertEqual(report["summary"]["total"], 2)


if __name__ == "__main__":
    unittest.main()
