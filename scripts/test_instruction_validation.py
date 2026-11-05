"""Acceptance tests for the opt-in instruction checks through the export API and CLI."""

from contextlib import redirect_stderr, redirect_stdout
from copy import deepcopy
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from test_export_validation import correspondence, export_documents, static_png
from validate_export import Validator, main, validate_batch, validate_export


REPOSITORY = Path(__file__).resolve().parents[1]
SCRIPT = REPOSITORY / "scripts/validate_export.py"
INSTRUCTION_CODES = {
    "empty_instruction", "orphan_annotation", "missing_move_destination",
    "missing_change_text", "missing_behavior_action", "constraint_flag_mismatch",
    "empty_correspondence_instruction", "unsupported_instruction_type",
}


class InstructionValidationTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="patchlens-instructions-", dir=Path.cwd())
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.serial = 0

    def bundle(self, mode="single", count=1):
        self.serial += 1
        folder = self.root / f"export {self.serial}"
        folder.mkdir()
        manifest, payload = export_documents(mode, count)
        for name in ("README.md", "instructions.md"):
            (folder / name).write_text("Synthetic instruction-check fixture.\n", encoding="utf-8")
        (folder / "annotated.png").write_bytes(static_png())
        self.write(folder, manifest, payload)
        return folder, manifest, payload

    def write(self, folder, manifest, payload):
        (folder / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
        (folder / "annotations.json").write_text(json.dumps(payload), encoding="utf-8")

    def check(self, folder, manifest, payload, **options):
        self.write(folder, manifest, payload)
        return validate_export(folder, check_instructions=True, **options)

    def cli(self, *arguments):
        return subprocess.run([sys.executable, "-B", str(SCRIPT), *map(str, arguments)],
                              capture_output=True, timeout=30, check=False)

    def snapshot(self, folder):
        return {str(path.relative_to(folder)): hashlib.sha256(path.read_bytes()).hexdigest()
                for path in folder.rglob("*") if path.is_file()}

    def assert_summary(self, report, *, annotations=1, correspondences=0,
                       warnings=0, errors=0, passed=True):
        checks = report["instructionChecks"]
        expected = dict(checkVersion="1.0", completed=True, passed=passed,
                        checkedAnnotations=annotations, checkedCorrespondences=correspondences,
                        warningCount=warnings, errorCount=errors)
        for key, value in expected.items():
            self.assertEqual(checks[key], value, (key, report))
        self.assertNotIn("skipReason", checks)

    def assert_skipped(self, report):
        self.assertFalse(report["valid"], report)
        checks = report["instructionChecks"]
        self.assertEqual(checks["checkVersion"], "1.0")
        self.assertIs(checks["completed"], False)
        self.assertIs(checks["passed"], False)
        self.assertTrue(checks["skipReason"].strip())
        for key in ("checkedAnnotations", "checkedCorrespondences", "warningCount", "errorCount"):
            self.assertEqual(checks[key], 0, (key, report))
        self.assertFalse(INSTRUCTION_CODES.intersection(issue["code"] for issue in report["issues"]))
        self.assertTrue(any(issue["severity"] == "error" for issue in report["issues"]))

    def assert_finding(self, report, code, path, *, severity="warning", identifier="A1"):
        matches = [issue for issue in report["issues"] if issue["code"] == code]
        self.assertEqual(len(matches), 1, report)
        self.assertEqual(matches[0]["severity"], severity)
        self.assertEqual(matches[0]["path"], path)
        self.assertIn(identifier, matches[0]["message"])

    def test_all_modes_accept_complete_instructions_and_correspondences(self):
        folders = []
        for mode in ("single", "beforeAfter", "variants"):
            with self.subTest(mode=mode):
                folder, manifest, payload = self.bundle(mode, count=2)
                folders.append(folder)
                payload["correspondences"] = [correspondence(mode)]
                payload["relations"] = [{"id": "R1", "from": "A1", "to": "A3", "relation": "align"}]
                report = self.check(folder, manifest, payload, check_images=True)
                self.assertTrue(report["valid"], report)
                self.assertEqual(report["issues"], [])
                self.assert_summary(report, annotations=2, correspondences=1)
                self.assertEqual(report["imageChecks"]["checkedFiles"], 1)
        result = self.cli(*folders, "--json", "--check-images", "--check-instructions", "--strict")
        self.assertEqual((result.returncode, result.stderr), (0, b""))
        batch = json.loads(result.stdout)
        self.assertTrue(batch["policyPassed"])
        self.assertEqual([item["report"]["mode"] for item in batch["results"]], ["single", "beforeAfter", "variants"])
        for item in batch["results"]:
            self.assert_summary(item["report"], annotations=2, correspondences=1)

    def test_committed_production_export_passes_combined_cli_without_changes(self):
        folder = REPOSITORY / "artifacts/promo/assets/export"
        before = self.snapshot(folder)
        result = self.cli(folder, "--json", "--strict", "--check-images", "--check-instructions")
        self.assertEqual((result.returncode, result.stderr), (0, b""))
        report = json.loads(result.stdout)
        self.assertTrue(report["valid"])
        self.assertTrue(report["policy"]["passed"])
        self.assertEqual(report["issues"], [])
        self.assert_summary(report, annotations=5)
        self.assertEqual(before, self.snapshot(folder))

    def test_empty_annotations_and_omitted_legacy_arrays_are_complete(self):
        for count in (0, 1):
            with self.subTest(count=count):
                folder, manifest, payload = self.bundle(count=count)
                payload["schemaVersion"] = "1.0.0"
                for key in ("excludedAnnotations", "relations", "directives", "correspondences"):
                    payload.pop(key)
                payload["futureOptional"] = {"explanation": [True, "retained"]}
                report = self.check(folder, manifest, payload)
                self.assertTrue(report["valid"], report)
                self.assertEqual(report["issues"], [])
                self.assert_summary(report, annotations=count)

    def test_blank_instructions_cover_notes_constraints_variants_and_unicode(self):
        cases = (("single", "spacing", False), ("single", "note", False),
                 ("single", "constraint", True), ("variants", "spacing", False))
        for mode, kind, protected in cases:
            for blank in ("", " \t\r\n", "\u00a0\u2003\u3000"):
                with self.subTest(mode=mode, kind=kind, blank=repr(blank)):
                    folder, manifest, payload = self.bundle(mode)
                    payload["annotations"][0].update(type=kind, doNotChange=protected, instruction=blank)
                    report = self.check(folder, manifest, payload)
                    self.assertTrue(report["valid"], report)
                    self.assert_finding(report, "empty_instruction", "annotations.json.annotations[0].instruction")
                    self.assert_summary(report, warnings=1, passed=False)

    def test_variants_use_common_instruction_when_overrides_are_absent_or_partial(self):
        for overrides in ([], [{"variantKey": "web", "instruction": "Use the web spacing."}]):
            with self.subTest(overrides=overrides):
                folder, manifest, payload = self.bundle("variants")
                annotation = payload["annotations"][0]
                annotation["variantRects"].append({"variantKey": "app", "rect": {"x": 0, "y": 0, "width": 20, "height": 20}})
                annotation["variantInstructions"] = overrides
                report = self.check(folder, manifest, payload)
                self.assertEqual(report["issues"], [])
                self.assert_summary(report)

    def test_variant_overrides_do_not_hide_a_missing_common_instruction(self):
        folder, manifest, payload = self.bundle("variants")
        payload["annotations"][0]["instruction"] = "\u3000"
        report = self.check(folder, manifest, payload)
        self.assert_finding(report, "empty_instruction", "annotations.json.annotations[0].instruction")
        self.assert_summary(report, warnings=1, passed=False)

    def test_missing_source_region_warns_even_when_a_destination_exists(self):
        for mode in ("single", "beforeAfter", "variants"):
            with self.subTest(mode=mode):
                folder, manifest, payload = self.bundle(mode)
                annotation = payload["annotations"][0]
                for field in ("rect", "beforeRect", "afterRect"):
                    annotation.pop(field, None)
                    manifest["annotations"][0].pop(field, None)
                annotation["variantRects"] = []
                annotation["variantInstructions"] = []
                annotation["destinationRect"] = {"x": 10, "y": 10, "width": 1, "height": 1}
                report = self.check(folder, manifest, payload)
                self.assert_finding(report, "orphan_annotation", "annotations.json.annotations[0]")
                self.assert_summary(report, warnings=1, passed=False)

    def test_before_after_accepts_each_one_sided_and_legacy_source_rectangle(self):
        for field in ("rect", "beforeRect", "afterRect"):
            with self.subTest(field=field):
                folder, manifest, payload = self.bundle("beforeAfter")
                for item in (payload["annotations"][0], manifest["annotations"][0]):
                    item.pop("beforeRect")
                    item.pop("afterRect")
                    item[field] = {"x": 0, "y": 0, "width": 1, "height": 1}
                report = self.check(folder, manifest, payload)
                self.assertEqual(report["issues"], [])
                self.assert_summary(report)

    def test_zero_size_negative_fractional_and_off_image_geometry_stays_allowed(self):
        for rect in ({"x": -20.5, "y": -3.25, "width": 0, "height": 0},
                     {"x": 9999, "y": 9999, "width": 0.5, "height": 0}):
            with self.subTest(rect=rect):
                folder, manifest, payload = self.bundle()
                payload["annotations"][0].update(type="move", rect=rect, destinationRect=deepcopy(rect))
                manifest["annotations"][0]["rect"] = deepcopy(rect)
                report = self.check(folder, manifest, payload)
                self.assertEqual(report["issues"], [])
                self.assert_summary(report)

    def test_single_move_requires_a_destination_even_with_move_delta(self):
        for delta in (None, {"dx": 12, "dy": -3}):
            with self.subTest(delta=delta):
                folder, manifest, payload = self.bundle()
                payload["annotations"][0]["type"] = "move"
                if delta is not None:
                    payload["annotations"][0]["moveDelta"] = delta
                report = self.check(folder, manifest, payload)
                self.assert_finding(report, "missing_move_destination", "annotations.json.annotations[0]")
                self.assert_summary(report, warnings=1, passed=False)

    def test_single_move_accepts_rect_or_anchor_without_inventing_anchor_semantics(self):
        destinations = (
            {"destinationRect": {"x": 0, "y": 0, "width": 0, "height": 0}},
            {"destinationAnchor": {"relativeTo": "header", "placement": "inside-end"}},
            {"destinationAnchor": {"relativeTo": "", "placement": ""}},
            {"destinationAnchor": {"relativeTo": "unexported element", "placement": "future-placement"}},
        )
        for destination in destinations:
            with self.subTest(destination=destination):
                folder, manifest, payload = self.bundle()
                payload["annotations"][0].update(type="move", **destination)
                report = self.check(folder, manifest, payload)
                self.assertEqual(report["issues"], [])
                self.assert_summary(report)

    def test_other_modes_do_not_acquire_single_move_destination_requirements(self):
        for mode in ("beforeAfter", "variants"):
            with self.subTest(mode=mode):
                folder, manifest, payload = self.bundle(mode)
                payload["annotations"][0]["type"] = "move"
                report = self.check(folder, manifest, payload)
                self.assertEqual(report["issues"], [])
                self.assert_summary(report)

    def test_copy_and_replace_warn_only_when_both_texts_are_missing_or_blank(self):
        for kind in ("copy", "replace"):
            for texts in ({}, {"before": "", "after": " \t"}, {"before": "\u3000"}, {"after": "\u00a0"}):
                with self.subTest(kind=kind, texts=texts):
                    folder, manifest, payload = self.bundle()
                    payload["annotations"][0].update(type=kind, **texts)
                    report = self.check(folder, manifest, payload)
                    self.assert_finding(report, "missing_change_text", "annotations.json.annotations[0]")
                    self.assert_summary(report, warnings=1, passed=False)

    def test_copy_and_replace_accept_either_nonblank_side(self):
        for kind in ("copy", "replace"):
            for texts in ({"before": "Remove this label"}, {"after": "New label"},
                          {"before": "\u3000", "after": "New label"}, {"before": "Old label", "after": ""}):
                with self.subTest(kind=kind, texts=texts):
                    folder, manifest, payload = self.bundle()
                    payload["annotations"][0].update(type=kind, **texts)
                    report = self.check(folder, manifest, payload)
                    self.assertEqual(report["issues"], [])
                    self.assert_summary(report)

    def test_behavior_missing_spec_or_blank_action_warns(self):
        for spec in (None, {"trigger": "tap", "action": ""}, {"trigger": "", "action": "\u3000"}):
            with self.subTest(spec=spec):
                folder, manifest, payload = self.bundle()
                payload["annotations"][0]["type"] = "behavior"
                if spec is not None:
                    payload["annotations"][0]["behaviorSpec"] = spec
                report = self.check(folder, manifest, payload)
                self.assert_finding(report, "missing_behavior_action", "annotations.json.annotations[0].behaviorSpec.action")
                self.assert_summary(report, warnings=1, passed=False)

    def test_behavior_accepts_optional_condition_and_existing_trigger_values(self):
        for spec in ({"trigger": "click", "action": "Open details"},
                     {"trigger": "", "action": "Open details", "condition": ""},
                     {"trigger": "future-trigger", "action": "Open details", "condition": "When available"}):
            with self.subTest(spec=spec):
                folder, manifest, payload = self.bundle()
                payload["annotations"][0].update(type="behavior", behaviorSpec=spec)
                report = self.check(folder, manifest, payload)
                self.assertEqual(report["issues"], [])
                self.assert_summary(report)

    def test_constraint_requires_true_flag_but_not_a_reason(self):
        for flag in (None, False, True):
            with self.subTest(flag=flag):
                folder, manifest, payload = self.bundle()
                annotation = payload["annotations"][0]
                annotation["type"] = "constraint"
                annotation.pop("doNotChange")
                if flag is not None:
                    annotation["doNotChange"] = flag
                report = self.check(folder, manifest, payload)
                if flag is True:
                    self.assertEqual(report["issues"], [])
                    self.assert_summary(report)
                else:
                    self.assert_finding(report, "constraint_flag_mismatch", "annotations.json.annotations[0].doNotChange")
                    self.assert_summary(report, warnings=1, passed=False)

    def test_protected_follow_up_can_preserve_a_nonconstraint_type(self):
        folder, manifest, payload = self.bundle()
        payload["annotations"][0].update(type="spacing", doNotChange=True, instruction="Keep the verified spacing.")
        report = self.check(folder, manifest, payload)
        self.assertEqual(report["issues"], [])
        self.assert_summary(report)

    def test_blank_correspondence_instruction_is_an_error_in_each_mode(self):
        for mode in ("single", "beforeAfter", "variants"):
            for blank in ("", " \t\n", "\u3000\u00a0"):
                with self.subTest(mode=mode, blank=repr(blank)):
                    folder, manifest, payload = self.bundle(mode)
                    item = correspondence(mode)
                    item["instruction"] = blank
                    payload["correspondences"] = [item]
                    report = self.check(folder, manifest, payload)
                    self.assertFalse(report["valid"])
                    self.assert_finding(report, "empty_correspondence_instruction",
                                        "annotations.json.correspondences[0].instruction", severity="error", identifier="C1")
                    self.assert_summary(report, correspondences=1, errors=1, passed=False)

    def test_unknown_type_warns_without_rejecting_future_priority_or_fields(self):
        folder, manifest, payload = self.bundle()
        payload["annotations"][0].update(type="future-change", priority="future-priority",
                                         futureMetadata={"enabled": True})
        report = self.check(folder, manifest, payload)
        self.assertTrue(report["valid"], report)
        self.assert_finding(report, "unsupported_instruction_type", "annotations.json.annotations[0].type")
        self.assert_summary(report, warnings=1, passed=False)

    def test_general_documented_types_do_not_gain_unrelated_requirements(self):
        for kind in ("layout", "spacing", "style", "resize", "add", "remove", "note"):
            with self.subTest(kind=kind):
                folder, manifest, payload = self.bundle()
                payload["annotations"][0].update(type=kind, priority="future-priority", futureField=True)
                report = self.check(folder, manifest, payload)
                self.assertEqual(report["issues"], [])
                self.assert_summary(report)

    def test_invalid_annotation_structure_skips_all_semantic_checks(self):
        mutations = (
            {"instruction": None}, {"type": []}, {"priority": ""}, {"doNotChange": "true"},
            {"before": None}, {"rect": None}, {"variantRects": None},
            {"type": "behavior", "behaviorSpec": {"trigger": "tap"}},
            {"type": "move", "destinationAnchor": {"relativeTo": "A1"}},
            {"type": "move", "destinationRect": {"x": 0, "y": 0, "width": -1, "height": 1}},
        )
        for mutation in mutations:
            with self.subTest(mutation=mutation):
                folder, manifest, payload = self.bundle()
                payload["annotations"][0]["instruction"] = ""
                payload["annotations"][0].update(mutation)
                report = self.check(folder, manifest, payload)
                self.assert_skipped(report)

    def test_invalid_document_shapes_and_json_skip_without_tracebacks(self):
        for filename in ("manifest.json", "annotations.json"):
            for document in ("null", "[]", "{", '{"annotations": null}'):
                with self.subTest(filename=filename, document=document):
                    folder, _, _ = self.bundle()
                    (folder / filename).write_text(document, encoding="utf-8")
                    result = self.cli(folder, "--json", "--check-instructions")
                    self.assertEqual((result.returncode, result.stderr), (1, b""))
                    self.assert_skipped(json.loads(result.stdout))

    def test_missing_folder_and_unreadable_json_have_explicit_skipped_summary(self):
        result = self.cli(self.root / "missing export", "--json", "--check-instructions")
        self.assertEqual((result.returncode, result.stderr), (1, b""))
        self.assert_skipped(json.loads(result.stdout))
        folder, _, _ = self.bundle()
        (folder / "annotations.json").unlink()
        self.assert_skipped(validate_export(folder, check_instructions=True))

    def test_png_error_skips_instructions_only_when_image_checks_are_requested(self):
        folder, manifest, payload = self.bundle()
        payload["annotations"][0]["instruction"] = ""
        self.write(folder, manifest, payload)
        (folder / "annotated.png").write_bytes(b"not a PNG")
        without_images = validate_export(folder, check_instructions=True)
        self.assert_summary(without_images, warnings=1, passed=False)
        report = validate_export(folder, check_instructions=True, check_images=True)
        self.assert_skipped(report)
        self.assertEqual(report["imageChecks"]["failedFiles"], 1)

    def test_existing_legacy_warning_does_not_skip_or_inflate_new_counts(self):
        for instruction in ("Apply common spacing.", ""):
            with self.subTest(instruction=instruction):
                folder, manifest, payload = self.bundle("variants")
                payload.pop("variants")
                payload["annotations"][0]["instruction"] = instruction
                report = self.check(folder, manifest, payload)
                self.assertTrue(report["valid"], report)
                self.assertIn("legacy_variant_metadata", [issue["code"] for issue in report["issues"]])
                if instruction:
                    self.assert_summary(report)
                else:
                    self.assert_summary(report, warnings=1, passed=False)

    def test_warning_cli_status_changes_only_under_strict_policy(self):
        folder, manifest, payload = self.bundle()
        payload["annotations"][0]["instruction"] = ""
        self.write(folder, manifest, payload)
        for strict in (False, True):
            with self.subTest(strict=strict):
                arguments = [folder, "--json", "--check-instructions"] + (["--strict"] if strict else [])
                result = self.cli(*arguments)
                self.assertEqual((result.returncode, result.stderr), (1 if strict else 0, b""))
                report = json.loads(result.stdout)
                self.assertTrue(report["valid"])
                self.assertEqual(report["issues"][0]["severity"], "warning")
                self.assert_summary(report, warnings=1, passed=False)
                if strict:
                    self.assertEqual(report["policy"], {"warningsAsErrors": True, "passed": False})
                else:
                    self.assertNotIn("policy", report)

    def test_correspondence_error_fails_cli_with_and_without_strict(self):
        folder, manifest, payload = self.bundle("beforeAfter")
        item = correspondence()
        item["instruction"] = ""
        payload["correspondences"] = [item]
        self.write(folder, manifest, payload)
        for strict in (False, True):
            with self.subTest(strict=strict):
                result = self.cli(folder, "--json", "--check-instructions", *(["--strict"] if strict else []))
                self.assertEqual((result.returncode, result.stderr), (1, b""))
                report = json.loads(result.stdout)
                self.assertFalse(report["valid"])
                self.assert_summary(report, correspondences=1, errors=1, passed=False)

    def test_batch_combines_png_strict_json_and_text_and_continues_after_failures(self):
        good, _, _ = self.bundle()
        warning, manifest, payload = self.bundle()
        payload["annotations"][0]["instruction"] = ""
        self.write(warning, manifest, payload)
        malformed, _, _ = self.bundle()
        (malformed / "annotations.json").write_text("{", encoding="utf-8")
        missing_text, manifest, payload = self.bundle("beforeAfter")
        item = correspondence()
        item["instruction"] = ""
        payload["correspondences"] = [item]
        self.write(missing_text, manifest, payload)
        broken_png, _, _ = self.bundle()
        (broken_png / "annotated.png").write_bytes(b"broken")
        legacy, manifest, payload = self.bundle("variants")
        payload.pop("variants")
        self.write(legacy, manifest, payload)
        folders = [warning, malformed, good, missing_text, broken_png, good, legacy]
        options = ["--check-instructions", "--check-images", "--strict"]
        result = self.cli(*folders, *options, "--json")
        self.assertEqual((result.returncode, result.stderr), (1, b""))
        report = json.loads(result.stdout)
        self.assertEqual([item["folder"] for item in report["results"]], list(map(str, folders)))
        self.assertEqual(report["summary"], dict(total=7, valid=4, invalid=3, withWarnings=2,
                                               policyPassed=2, policyFailed=5))
        self.assertFalse(report["policyPassed"])
        self.assertEqual(report["results"][2], report["results"][5])
        checks = [item["report"]["instructionChecks"] for item in report["results"]]
        self.assertEqual([item["completed"] for item in checks], [True, False, True, True, False, True, True])
        self.assertEqual([item["passed"] for item in checks], [False, False, True, False, False, True, True])
        text = self.cli(*folders, *options)
        self.assertEqual((text.returncode, text.stderr), (1, b""))
        self.assertEqual(text.stdout.count(b"Folder: "), 7)
        self.assertEqual(text.stdout.count(b"Instruction checks: "), 7)
        self.assertEqual(text.stdout.count(b"Instruction checks: NOT RUN"), 2)
        self.assertIn(b"empty_correspondence_instruction", text.stdout)

    def test_without_flag_keeps_incomplete_instruction_behavior_and_report_shape(self):
        folder, manifest, payload = self.bundle()
        payload["annotations"][0].update(type="move", instruction="")
        self.write(folder, manifest, payload)
        for images in (False, True):
            with self.subTest(images=images):
                default = validate_export(folder, check_images=images)
                explicit = validate_export(folder, check_images=images, check_instructions=False)
                self.assertEqual(default, explicit)
                self.assertNotIn("instructionChecks", default)
                self.assertEqual(default["issues"], [])
                result = self.cli(folder, "--json", "--strict", *(["--check-images"] if images else []))
                self.assertEqual((result.returncode, result.stderr), (0, b""))
                report = json.loads(result.stdout)
                self.assertNotIn("instructionChecks", report)
                self.assertTrue(report["policy"]["passed"])

    def test_issue_cap_keeps_total_semantic_counts_including_omitted_errors(self):
        for with_error in (False, True):
            with self.subTest(with_error=with_error):
                folder, manifest, payload = self.bundle(count=101)
                for annotation in payload["annotations"]:
                    annotation["instruction"] = ""
                if with_error:
                    item = correspondence("single")
                    item["instruction"] = ""
                    payload["correspondences"] = [item]
                report = self.check(folder, manifest, payload)
                self.assertFalse(report["valid"])
                self.assertEqual(len(report["issues"]), 101)
                self.assertEqual([issue["code"] for issue in report["issues"][:100]], ["empty_instruction"] * 100)
                self.assertEqual(report["issues"][-1]["code"], "issue_limit")
                self.assertEqual(report["issues"][-1]["severity"], "error")
                self.assert_summary(report, annotations=101, correspondences=1 if with_error else 0,
                                    warnings=101, errors=1 if with_error else 0, passed=False)

    def test_long_ids_and_control_characters_use_existing_batch_limits_and_escaping(self):
        folder, manifest, payload = self.bundle()
        identifier = "A\n\x1b[31m\u202e" + "x" * 6000
        manifest["annotations"][0]["id"] = identifier
        payload["annotations"][0].update(id=identifier, instruction="")
        self.write(folder, manifest, payload)
        single = validate_export(folder, check_instructions=True)
        self.assertGreater(len(single["issues"][0]["message"]), 2048)
        result = self.cli(folder, folder, "--json", "--check-instructions")
        self.assertEqual((result.returncode, result.stderr), (0, b""))
        self.assertNotIn(b"\x1b", result.stdout)
        self.assertNotIn("\u202e".encode(), result.stdout)
        for item in json.loads(result.stdout)["results"]:
            self.assert_summary(item["report"], warnings=1, passed=False)
            for issue in item["report"]["issues"]:
                self.assertLessEqual(len(issue["path"]), 2048)
                self.assertLessEqual(len(issue["message"]), 2048)
                self.assertIn("[truncated]", issue["message"])
        text = self.cli(folder, folder, "--check-instructions")
        self.assertEqual(text.returncode, 0)
        self.assertNotIn(b"\x1b", text.stdout)
        self.assertNotIn("\u202e".encode(), text.stdout)
        self.assertEqual(text.stdout.count(b"[warning empty_instruction]"), 2)

    def test_json_resource_limit_prevents_instruction_scanning(self):
        folder, manifest, payload = self.bundle()
        payload["annotations"][0]["instruction"] = ""
        self.write(folder, manifest, payload)
        with patch("validate_export.MAX_JSON_BYTES", 16):
            report = validate_export(folder, check_instructions=True)
        self.assert_skipped(report)
        self.assertIn("resource_limit", [issue["code"] for issue in report["issues"]])

    def test_interruption_during_instruction_scan_emits_no_report_and_closes_descriptors(self):
        good, _, _ = self.bundle()
        interrupted, manifest, payload = self.bundle()
        payload["annotations"][0]["instruction"] = ""
        self.write(interrupted, manifest, payload)
        opened = []
        original_open, original_issue = os.open, Validator.issue

        def track_open(*args, **kwargs):
            fd = original_open(*args, **kwargs)
            opened.append(fd)
            return fd

        def interrupt_on_instruction(validator, code, path, message, severity="error"):
            if code == "empty_instruction":
                raise KeyboardInterrupt
            return original_issue(validator, code, path, message, severity)

        stdout, stderr = io.StringIO(), io.StringIO()
        with patch("validate_export.os.open", side_effect=track_open), \
                patch.object(Validator, "issue", interrupt_on_instruction), \
                redirect_stdout(stdout), redirect_stderr(stderr):
            result = main([str(good), str(interrupted), "--json", "--check-images", "--check-instructions"])
        self.assertEqual(result, 130)
        self.assertEqual(stdout.getvalue(), "")
        self.assertIn("interrupted", stderr.getvalue())
        self.assertTrue(opened)
        for fd in set(opened):
            with self.assertRaises(OSError):
                os.fstat(fd)

    def test_normal_failed_and_repaired_runs_are_deterministic_and_read_only(self):
        good, _, _ = self.bundle()
        bad, manifest, payload = self.bundle("beforeAfter")
        item = correspondence()
        item["instruction"] = ""
        payload["correspondences"] = [item]
        self.write(bad, manifest, payload)
        before = self.snapshot(self.root)
        options = ["--json", "--strict", "--check-images", "--check-instructions"]
        first = self.cli(good, bad, *options)
        self.assertEqual(first.returncode, 1)
        self.assertEqual(first.stdout, self.cli(good, bad, *options).stdout)
        self.assertEqual(before, self.snapshot(self.root))
        payload["correspondences"][0]["instruction"] = "Align the target with the reference."
        self.write(bad, manifest, payload)
        repaired = self.snapshot(self.root)
        second = self.cli(good, bad, *options)
        self.assertEqual((second.returncode, second.stderr), (0, b""))
        self.assertEqual(second.stdout, self.cli(good, bad, *options).stdout)
        self.assertEqual(repaired, self.snapshot(self.root))

    def test_completed_and_skipped_batch_paths_close_file_descriptors(self):
        good, _, _ = self.bundle()
        bad, manifest, payload = self.bundle()
        payload["annotations"][0]["instruction"] = ""
        self.write(bad, manifest, payload)
        skipped, _, _ = self.bundle()
        (skipped / "annotated.png").write_bytes(b"invalid")
        opened = []
        original_open = os.open

        def track_open(*args, **kwargs):
            fd = original_open(*args, **kwargs)
            opened.append(fd)
            return fd

        with patch("validate_export.os.open", side_effect=track_open):
            report = validate_batch(list(map(str, (good, bad, skipped))), check_images=True,
                                    check_instructions=True, strict=True)
        self.assertFalse(report["policyPassed"])
        self.assertEqual(report["summary"]["policyPassed"], 1)
        self.assertTrue(opened)
        for fd in set(opened):
            with self.assertRaises(OSError):
                os.fstat(fd)

    def test_instruction_check_does_not_add_file_opens_to_existing_validation(self):
        folder, _, _ = self.bundle()
        original_open = os.open
        opened = []

        def track_open(path, *args, **kwargs):
            opened.append(str(path))
            return original_open(path, *args, **kwargs)

        with patch("validate_export.os.open", side_effect=track_open):
            validate_export(folder, check_images=True)
            baseline = list(opened)
            opened.clear()
            report = validate_export(folder, check_images=True, check_instructions=True)
        self.assert_summary(report)
        self.assertEqual(opened, baseline)

    def test_cli_help_exposes_the_opt_in_flag_and_existing_strict_option(self):
        result = self.cli("--help")
        self.assertEqual((result.returncode, result.stderr), (0, b""))
        self.assertIn(b"--check-instructions", result.stdout)
        self.assertIn(b"--strict", result.stdout)


if __name__ == "__main__":
    unittest.main()
