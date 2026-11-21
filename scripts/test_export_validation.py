"""Synthetic export bundles plus a committed production export exercise the read-only CLI."""

from copy import deepcopy
from contextlib import redirect_stderr, redirect_stdout
import hashlib
import io
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import time
import tracemalloc
import unittest
from unittest.mock import patch
import zlib

from validate_export import CORE_FILES, JSON_READ_BYTES, MAX_JSON_BYTES, Validator, main, validate_export


REPOSITORY = Path(__file__).resolve().parents[1]
SCRIPT = REPOSITORY / "scripts/validate_export.py"
RECT = {"x": -2, "y": 4, "width": 30, "height": 0}


def export_documents(mode="single", count=2):
    annotations, mapped = [], []
    for i in range(count):
        identifier = f"A{i * 2 + 1}"  # Gaps from candidates/exclusions are legitimate display labels.
        geometry = ({"rect": deepcopy(RECT)} if mode == "single" else
                    {"beforeRect": deepcopy(RECT), "afterRect": {**RECT, "y": 10}} if mode == "beforeAfter" else {})
        annotation = {"id": identifier, "type": "spacing", "instruction": "Use a larger gap.",
                      "priority": "medium", "doNotChange": False, **geometry}
        if mode == "variants":
            annotation["variantRects"] = [{"variantKey": "web", "rect": deepcopy(RECT)}]
            annotation["variantInstructions"] = [{"variantKey": "web", "instruction": "Web only."}]
        annotations.append(annotation)
        mapped.append({"id": identifier, **deepcopy(geometry)})
    manifest = {
        "schemaVersion": "1.0.0", "generator": "PatchLens", "kind": "ui-change-request", "mode": mode,
        "coordinateSystem": {"origin": "top-left", "unit": "image-pixel"},
        "image": {"width": 800, "height": 600, "scale": 2},
        "files": [{"name": name, "role": name} for name in CORE_FILES],
        "readOrder": list(CORE_FILES),
        "sourceOfTruth": {"intent": "instructions.md", "geometry": "annotations.json", "visual": "annotated.png"},
        "annotations": mapped,
    }
    payload = {"schemaVersion": "1.5.0", "screenName": "Test", "goal": "Improve spacing", "mode": mode,
               "imageWidth": 800, "imageHeight": 600, "annotations": annotations,
               "excludedAnnotations": [{"id": "A2", "reason": "Duplicate instruction"}],
               "relations": [], "directives": [], "correspondences": []}
    if mode == "variants":
        payload["variants"] = [{"key": "web", "label": "Web", "imageWidth": 800, "imageHeight": 600},
                               {"key": "app", "label": "App", "imageWidth": 390, "imageHeight": 844}]
    return manifest, payload


def correspondence(mode="beforeAfter"):
    kind = "variant" if mode == "variants" else "role"
    values = ("web", "app") if mode == "variants" else ("before", "after") if mode == "beforeAfter" else ("source", "source")
    return {"id": "C1", "parity": "mismatch", "instruction": "Align these controls.", "priority": "high",
            "reference": {"imageRef": {"kind": kind, "value": values[0]}, "rect": deepcopy(RECT)},
            "target": {"imageRef": {"kind": kind, "value": values[1]}, "rect": deepcopy(RECT)}}


class ExportValidationTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="patchlens-export-", dir=Path.cwd())
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name) / "export with spaces"
        self.root.mkdir()
        self.manifest, self.payload = export_documents()
        for name in ("README.md", "instructions.md", "annotated.png"):
            (self.root / name).write_bytes(b"synthetic nonempty file; image decoding is outside this check")
        self.write()

    def write(self):
        (self.root / "manifest.json").write_text(json.dumps(self.manifest), encoding="utf-8")
        (self.root / "annotations.json").write_text(json.dumps(self.payload), encoding="utf-8")

    def report(self):
        self.write()
        return validate_export(self.root)

    def assert_valid(self, report):
        self.assertTrue(report["valid"], report["issues"])

    def assert_issue(self, report, code):
        self.assertFalse(report["valid"], report)
        self.assertIn(code, [issue["code"] for issue in report["issues"]], report)

    def cli(self, *arguments):
        return subprocess.run([sys.executable, "-B", str(SCRIPT), *map(str, arguments)],
                              capture_output=True, timeout=30, check=False)

    def test_real_committed_export_is_accepted(self):
        report = validate_export(REPOSITORY / "artifacts/promo/assets/export")
        self.assert_valid(report)
        self.assertEqual(report["mode"], "single")
        self.assertEqual(report["counts"]["annotations"], 5)
        self.assertEqual(report["issues"], [])

    def test_all_modes_and_non_contiguous_ids(self):
        for mode in ("single", "beforeAfter", "variants"):
            with self.subTest(mode=mode):
                self.manifest, self.payload = export_documents(mode)
                self.payload["correspondences"] = [correspondence(mode)]
                self.payload["relations"] = [{"id": "R1", "from": "A1", "to": "A3", "relation": "align"}]
                report = self.report()
                self.assert_valid(report)
                self.assertEqual(report["counts"]["annotations"], 2)
                self.assertEqual(report["counts"]["excludedAnnotations"], 1)
                self.assertEqual(report["counts"]["correspondences"], 1)

    def test_empty_annotations_and_unknown_dimensions(self):
        self.manifest, self.payload = export_documents(count=0)
        self.manifest["image"].update(width=0, height=0)
        self.payload.update(imageWidth=0, imageHeight=0)
        self.assert_valid(self.report())

    def test_legacy_versions_omitted_arrays_and_additive_fields(self):
        for version in ("1.0.0", "1.4.0", "01.05.00", "0.9.0"):
            with self.subTest(version=version):
                self.payload["schemaVersion"] = version
                for key in ("relations", "directives", "correspondences", "excludedAnnotations"):
                    self.payload.pop(key, None)
                self.payload["futureOptional"] = {"data": [True, "allowed"]}
                self.payload["annotations"][0]["additionalNote"] = "Kept by another producer"
                self.assert_valid(self.report())

    def test_visible_text_lines_are_accepted_and_malformed_values_rejected(self):
        self.payload["annotations"][0]["visibleText"] = ["Sign in", "ログイン"]
        self.assert_valid(self.report())
        for value in ([], [""], ["  "], [1], "Sign in", None, [["nested"]]):
            with self.subTest(value=value):
                self.payload["annotations"][0]["visibleText"] = value
                self.assert_issue(self.report(), "invalid_type")

    def test_code_hints_are_accepted_for_annotations_and_the_screen_and_malformed_values_rejected(self):
        hints = [dict(kind="file", value="src/Login.tsx:42"), dict(kind="selector", value=".btn-primary")]
        self.payload["annotations"][0]["codeHints"] = hints
        self.payload["codeHints"] = [dict(kind="route", value="/login")]
        self.assert_valid(self.report())
        # 将来追加される種類は、形が正しければ受け入れる（追加フィールドと同じ互換方針）。
        self.payload["codeHints"] = [dict(kind="storybook", value="Login/Default", note="extra")]
        self.assert_valid(self.report())
        del self.payload["codeHints"]
        for value in ([], [dict(kind="file")], [dict(kind="file", value="  ")], [dict(kind="", value="a")],
                      [dict(kind=1, value="a")], ["file: a"], "file: a", None, dict(kind="file", value="a")):
            for owner in (self.payload["annotations"][0], self.payload):
                with self.subTest(value=value, top_level=owner is self.payload):
                    owner["codeHints"] = value
                    self.assert_issue(self.report(), "invalid_type")
                    owner["codeHints"] = hints
            del self.payload["codeHints"]

    def test_annotation_order_and_additive_rect_fields_do_not_change_comparison(self):
        self.payload["annotations"].reverse()
        self.payload["annotations"][0]["rect"]["extraMetadata"] = "not geometry"
        self.assert_valid(self.report())

    def test_legacy_before_after_target_rect_is_accepted(self):
        self.manifest, self.payload = export_documents("beforeAfter")
        self.manifest["annotations"][0]["rect"] = deepcopy(RECT)
        self.payload["annotations"][0]["rect"] = deepcopy(RECT)
        self.assert_valid(self.report())

    def test_optional_human_outputs_are_independent(self):
        for name in ("human_summary.md", "human_annotated.png", "conformance.md"):
            with self.subTest(name=name):
                self.manifest, self.payload = export_documents()
                self.manifest["files"].append({"name": name, "role": "optional"})
                (self.root / name).write_bytes(b"output")
                if name == "conformance.md":
                    self.manifest["readOrder"].append(name)
                self.assert_valid(self.report())

    def test_source_images_can_use_arbitrary_collision_resolved_names(self):
        directory = self.root / "source-images"
        directory.mkdir()
        (directory / "web-2.png").write_bytes(b"image")
        self.manifest["files"].append({"name": "source-images/", "role": "source"})
        self.assert_valid(self.report())

    def test_directory_enumeration_stops_at_the_resource_limit(self):
        directory = self.root / "source-images"
        directory.mkdir()
        for number in range(3):
            (directory / f"image-{number}.png").write_bytes(b"image")
        self.manifest["files"].append({"name": "source-images/", "role": "source"})
        self.write()
        with patch("validate_export.MAX_DIRECTORY_ENTRIES", 2):
            self.assert_issue(validate_export(self.root), "resource_limit")

    def test_mode_and_dimensions_must_agree(self):
        for key, value, code in (("mode", "beforeAfter", "mode_mismatch"),
                                 ("imageWidth", 801, "dimension_mismatch"),
                                 ("imageHeight", 601, "dimension_mismatch")):
            with self.subTest(key=key):
                self.manifest, self.payload = export_documents()
                self.payload[key] = value
                self.assert_issue(self.report(), code)

    def test_geometry_and_id_sets_must_agree(self):
        self.payload["annotations"][0]["rect"]["x"] += 1
        self.assert_issue(self.report(), "geometry_mismatch")
        self.manifest, self.payload = export_documents()
        self.manifest["annotations"][0]["id"] = "A99"
        self.assert_issue(self.report(), "annotation_id_mismatch")
        self.manifest, self.payload = export_documents("beforeAfter")
        del self.payload["annotations"][0]["afterRect"]
        self.assert_issue(self.report(), "geometry_mismatch")

    def test_negative_coordinates_zero_sides_and_outside_image_rectangles_are_allowed(self):
        value = {"x": -20.5, "y": 9999, "width": 0, "height": 40}
        self.manifest["annotations"][0]["rect"] = value
        self.payload["annotations"][0]["rect"] = value
        self.assert_valid(self.report())

    def test_duplicate_and_conflicting_ids(self):
        self.payload["annotations"].append(deepcopy(self.payload["annotations"][0]))
        self.assert_issue(self.report(), "duplicate_id")
        self.manifest, self.payload = export_documents()
        self.payload["excludedAnnotations"][0]["id"] = "A1"
        self.assert_issue(self.report(), "conflicting_annotation_status")

    def test_relation_cannot_reference_an_excluded_or_unknown_annotation(self):
        for endpoint in ("A2", "A99", [], None):
            with self.subTest(endpoint=endpoint):
                self.payload["relations"] = [{"id": "R1", "from": "A1", "to": endpoint, "relation": "align"}]
                self.assert_issue(self.report(), "missing_annotation")

    def test_variant_references_and_overrides(self):
        self.manifest, self.payload = export_documents("variants")
        self.payload["annotations"][0]["variantRects"][0]["variantKey"] = "missing"
        self.assert_issue(self.report(), "missing_variant")
        self.manifest, self.payload = export_documents("variants")
        self.payload["annotations"][0]["variantInstructions"][0]["variantKey"] = "app"
        self.assert_issue(self.report(), "missing_variant_rect")
        self.manifest, self.payload = export_documents("variants")
        self.payload["variants"].append(deepcopy(self.payload["variants"][0]))
        self.assert_issue(self.report(), "duplicate_id")

    def test_legacy_variants_warn_without_claiming_panel_verification(self):
        self.manifest, self.payload = export_documents("variants")
        del self.payload["variants"]
        self.payload["correspondences"] = [correspondence("variants")]
        report = self.report()
        self.assert_valid(report)
        self.assertIsNone(report["counts"]["variants"])
        self.assertEqual(report["issues"][0]["code"], "legacy_variant_metadata")
        self.assertEqual(report["issues"][0]["severity"], "warning")
        self.payload["annotations"][0]["variantInstructions"][0]["variantKey"] = "missing"
        self.assert_issue(self.report(), "missing_variant_rect")

    def test_correspondence_references_are_mode_specific(self):
        for mode, kind, value in (("single", "role", "before"), ("beforeAfter", "role", "source"),
                                  ("variants", "variant", "missing"), ("beforeAfter", "variant", "web"),
                                  ("variants", "role", "source")):
            with self.subTest(mode=mode, kind=kind, value=value):
                self.manifest, self.payload = export_documents(mode)
                item = correspondence(mode)
                item["target"]["imageRef"] = {"kind": kind, "value": value}
                self.payload["correspondences"] = [item]
                self.assert_issue(self.report(), "missing_image_reference")

    def test_directive_candidate_exclusion_is_an_explicit_warning(self):
        self.payload["directives"] = [{"id": "D1", "type": "modernize", "appliesTo": "wholeImage", "priority": "medium", "excludes": ["A99"]}]
        report = self.report()
        self.assert_valid(report)
        self.assertEqual(report["issues"][0]["code"], "unresolved_directive_exclusion")

    def test_missing_empty_and_wrong_type_files(self):
        for name in (*CORE_FILES, "README.md"):
            with self.subTest(name=name):
                original = (self.root / name).read_bytes()
                (self.root / name).unlink()
                self.assertFalse(validate_export(self.root)["valid"])
                (self.root / name).write_bytes(b"")
                self.assertFalse(validate_export(self.root)["valid"])
                (self.root / name).unlink()
                (self.root / name).mkdir()
                self.assertFalse(validate_export(self.root)["valid"])
                (self.root / name).rmdir()
                (self.root / name).write_bytes(original)

    def test_missing_optional_file_and_empty_declared_directory(self):
        self.manifest["files"].append({"name": "human_summary.md", "role": "human"})
        self.assert_issue(self.report(), "unreadable_file")
        self.manifest["files"][-1] = {"name": "source-images/", "role": "source"}
        (self.root / "source-images").mkdir()
        self.assert_issue(self.report(), "empty_file")

    def test_manifest_inventory_read_order_and_source_of_truth(self):
        self.manifest["files"].pop()
        self.assert_issue(self.report(), "missing_manifest_entry")
        self.manifest, self.payload = export_documents()
        self.manifest["readOrder"].append("missing.txt")
        self.assert_issue(self.report(), "missing_reference")
        self.manifest, self.payload = export_documents()
        self.manifest["sourceOfTruth"]["geometry"] = "instructions.md"
        self.assert_issue(self.report(), "source_of_truth")
        self.manifest, self.payload = export_documents()
        self.manifest["coordinateSystem"]["origin"] = "bottom-left"
        self.assert_issue(self.report(), "coordinate_system")

    def test_unsafe_declared_paths(self):
        for name in ("../outside.txt", "/etc/passwd", "C:\\private.txt", "C:private.txt", "//host/path", "images/../../x", "./x", "a\x00b"):
            with self.subTest(name=name):
                self.manifest["files"] = [{"name": entry, "role": entry} for entry in CORE_FILES]
                self.manifest["files"].append({"name": name, "role": "extra"})
                self.assert_issue(self.report(), "unsafe_path")

    def test_external_symlinks_are_rejected_without_opening_the_target(self):
        outside = Path(self.temporary.name) / "outside.json"
        outside.write_text(json.dumps(self.payload))
        target = self.root / "annotations.json"
        target.unlink()
        target.symlink_to(outside)
        with patch("validate_export.os.open", wraps=os.open) as opened:
            report = validate_export(self.root)
        self.assert_issue(report, "unsafe_path")
        self.assertNotIn(str(outside), [str(call.args[0]) for call in opened.call_args_list])

    def test_external_directory_symlink_and_nested_source_symlink_are_rejected(self):
        outside = Path(self.temporary.name) / "outside"
        outside.mkdir()
        (outside / "image.png").write_bytes(b"private")
        (self.root / "source-images").symlink_to(outside, target_is_directory=True)
        self.manifest["files"].append({"name": "source-images/", "role": "source"})
        self.assert_issue(self.report(), "unsafe_path")
        (self.root / "source-images").unlink()
        (self.root / "source-images").mkdir()
        (self.root / "source-images/image.png").symlink_to(outside / "image.png")
        self.assert_issue(self.report(), "unsafe_path")

    def test_internal_file_symlink_is_allowed(self):
        (self.root / "instructions.md").rename(self.root / "local-copy.md")
        (self.root / "instructions.md").symlink_to("local-copy.md")
        self.assert_valid(validate_export(self.root))

    def test_special_file_is_rejected_without_blocking(self):
        (self.root / "annotated.png").unlink()
        os.mkfifo(self.root / "annotated.png")
        with patch("validate_export.os.open", wraps=os.open) as opened:
            self.assert_issue(validate_export(self.root), "invalid_file_type")
        self.assertNotIn("annotated.png", [str(call.args[0]) for call in opened.call_args_list])
        result = self.cli(self.root, "--json")
        self.assertEqual(result.returncode, 1)
        self.assert_issue(json.loads(result.stdout), "invalid_file_type")
        self.assertEqual(result.stderr, b"")

    def test_invalid_json_duplicate_keys_and_nonfinite_values(self):
        for raw in (b"{", b'{"x":1,"x":2}', b'{"x":NaN}', b'{"x":Infinity}', b'{"x":1e400}', b"\xff"):
            with self.subTest(raw=raw):
                (self.root / "annotations.json").write_bytes(raw)
                self.assert_issue(validate_export(self.root), "invalid_json")

    def test_surrogate_strings_fail_cleanly_in_both_output_modes(self):
        self.payload["annotations"][0]["id"] = "\ud800"
        self.write()
        for arguments in ((self.root,), (self.root, "--json")):
            result = self.cli(*arguments)
            self.assertEqual(result.returncode, 1)
            self.assertNotIn(b"Traceback", result.stdout + result.stderr)
            self.assertEqual(result.stderr, b"")

    def test_surrogate_escape_detection_keeps_valid_text_and_rejects_isolated_keys(self):
        # Paired surrogates and escaped backslashes contain "\ud8" byte sequences, so they take
        # the per-string check and must stay valid; an isolated surrogate in a key must not.
        for text in ("\U0001F600 emoji", "literal \\ud800 text", "é"):
            with self.subTest(text=text):
                self.manifest, self.payload = export_documents()
                self.payload["goal"] = text
                self.assert_valid(self.report())
        self.manifest, self.payload = export_documents()
        self.payload["annotations"][0]["x\ud800"] = 1
        report = self.report()
        self.assert_issue(report, "invalid_json")
        self.assertIn("UnicodeEncodeError", report["issues"][0]["message"])

    def test_json_nesting_boundary_and_first_error_order(self):
        path = self.root / "annotations.json"
        cases = (("[" * 63 + "0" + "]" * 63, "invalid_type"), ("[" * 64 + "0" + "]" * 64, "resource_limit"),
                 ("[" * 64 + "]" * 64, "invalid_type"), ("[" * 65 + "]" * 65, "resource_limit"),
                 # The first problem in document order wins, as before.
                 ('["\\ud800",' + "[" * 70 + "]" * 70 + "]", "invalid_json"),
                 ("[" + "[" * 70 + "]" * 70 + ',"\\ud800"]', "resource_limit"),
                 ("[1e999," + "[" * 70 + "]" * 70 + "]", "invalid_json"))
        for raw, code in cases:
            with self.subTest(raw=raw[:12], code=code):
                path.write_text(raw)
                self.assertEqual(validate_export(self.root)["issues"][0]["code"], code)

    def test_fractional_and_integer_rects_validate_alike(self):
        for rect in ({"x": 1.5, "y": 2.25, "width": 3.0, "height": 0.5}, {"x": 1, "y": 2.0, "width": 3, "height": 4}):
            with self.subTest(rect=rect):
                self.manifest, self.payload = export_documents()
                self.payload["annotations"][0]["rect"] = dict(rect)
                self.manifest["annotations"][0]["rect"] = dict(rect)
                self.assert_valid(self.report())
        self.manifest, self.payload = export_documents()
        self.payload["annotations"][0]["rect"]["x"] = 2 ** 63 - 1024 - 30  # edge exactly at the limit
        self.manifest["annotations"][0]["rect"]["x"] = 2 ** 63 - 1024 - 30
        self.assert_valid(self.report())

    def test_malformed_json_types_do_not_raise(self):
        for value in (None, True, 1, "value", [], {}):
            for key in ("annotations", "relations", "directives", "correspondences", "excludedAnnotations"):
                with self.subTest(value=value, key=key):
                    self.manifest, self.payload = export_documents()
                    self.payload[key] = value
                    if type(value) is list:
                        self.payload[key] = [None, True, [], {"id": []}]
                    self.assertFalse(self.report()["valid"])
        for value in ([], None, 3, "value"):
            self.payload = value
            self.assertFalse(self.report()["valid"])

    def test_numeric_booleans_negative_sizes_and_coordinate_overflow_are_rejected(self):
        for field, value in (("x", True), ("width", -1), ("y", 10 ** 30), ("height", [])):
            with self.subTest(field=field, value=value):
                self.manifest, self.payload = export_documents()
                self.payload["annotations"][0]["rect"][field] = value
                self.assert_issue(self.report(), "invalid_number")
        self.manifest, self.payload = export_documents()
        self.payload["annotations"][0]["rect"].update(x=2 ** 63 - 1024, width=2048)
        self.assert_issue(self.report(), "invalid_rect")
        self.manifest, self.payload = export_documents()
        self.payload["imageWidth"] = True
        self.assert_issue(self.report(), "invalid_number")
        self.manifest, self.payload = export_documents()
        self.payload["annotations"][0]["numericDelta"] = {"property": "gap", "unit": "px", "beforeValue": True, "afterValue": 4}
        self.assert_issue(self.report(), "invalid_number")

    def test_unsupported_versions_are_errors(self):
        for value in ("1.5.1", "1.6.0", "2.0.0", "1.5", "1.5.0-preview", {}, True, "1." + "9" * 100 + ".0"):
            with self.subTest(value=value):
                self.payload["schemaVersion"] = value
                self.assert_issue(self.report(), "unsupported_version")
        self.manifest["schemaVersion"] = "1.0.1"
        self.assert_issue(self.report(), "manifest_contract")

    def test_json_size_and_nesting_limits(self):
        path = self.root / "annotations.json"
        with path.open("wb") as stream:
            stream.truncate(MAX_JSON_BYTES + 1)
        self.assert_issue(validate_export(self.root), "resource_limit")
        path.write_text('[' * 70 + '0' + ']' * 70)
        self.assert_issue(validate_export(self.root), "resource_limit")
        path.write_text('[' * 1500 + '0' + ']' * 1500)
        self.assert_issue(validate_export(self.root), "resource_limit")

    def test_report_is_deterministic_and_never_changes_inputs(self):
        def snapshot():
            return {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in self.root.iterdir() if path.is_file()}
        for broken in (False, True):
            if broken:
                self.payload["imageHeight"] = 7
                self.write()
            before = snapshot()
            first = validate_export(self.root)
            self.assertEqual(first, validate_export(self.root))
            self.assertEqual(before, snapshot())
        self.payload["imageHeight"] = 600
        self.assert_valid(self.report())  # A failed check does not prevent retry after correction.

    def test_cli_process_contract_and_help(self):
        result = self.cli(self.root, "--json")
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stderr, b"")
        self.assert_valid(json.loads(result.stdout))
        self.assertIn("PNG format and decoding", " ".join(json.loads(result.stdout)["limitations"]))
        result = self.cli(self.root)
        self.assertEqual(result.returncode, 0)
        self.assertIn(b"Scope:", result.stdout)
        self.assertEqual(result.stderr, b"")
        result = self.cli(self.root / "missing", "--json")
        self.assertEqual(result.returncode, 1)
        self.assertFalse(json.loads(result.stdout)["valid"])
        self.assertEqual(result.stderr, b"")
        for arguments in ((), ("--unknown",)):
            result = self.cli(*arguments)
            self.assertEqual(result.returncode, 2)
            self.assertEqual(result.stdout, b"")
            self.assertTrue(result.stderr)
        result = self.cli("--help")
        self.assertEqual(result.returncode, 0)
        self.assertIn(b"PNG format", result.stdout)
        self.assertIn(b"1.5.0", result.stdout)

    def test_large_bundle_records_time_and_memory_without_machine_specific_threshold(self):
        self.manifest, self.payload = export_documents(count=5000)
        self.write()
        tracemalloc.start()
        started = time.perf_counter()
        report = validate_export(self.root)
        elapsed = time.perf_counter() - started
        _, peak = tracemalloc.get_traced_memory()
        tracemalloc.stop()
        self.assert_valid(report)
        self.assertEqual(report["counts"]["annotations"], 5000)
        print(json.dumps({"export_validation_benchmark": {"annotations": 5000, "seconds": round(elapsed, 4), "peak_bytes": peak}}))


def static_png(width=2, height=1):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    raster = (b"\x00" + b"\x00\x7f\xff\xff" * width) * height
    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raster)) + chunk(b"IEND", b""))


class ExportWorkflowTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="patchlens-workflows-", dir=Path.cwd())
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.serial = 0

    def bundle(self, mode="single", *, name=None, png=False, legacy=False):
        self.serial += 1
        folder = self.root / (name or f"export {self.serial}")
        folder.mkdir()
        manifest, payload = export_documents(mode)
        if legacy:
            payload.pop("variants", None)
        (folder / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
        (folder / "annotations.json").write_text(json.dumps(payload), encoding="utf-8")
        for filename in ("README.md", "instructions.md"):
            (folder / filename).write_text("synthetic bundle", encoding="utf-8")
        (folder / "annotated.png").write_bytes(static_png() if png else b"legacy unchecked image bytes")
        return folder

    def add_entry(self, folder, name):
        path = folder / "manifest.json"
        manifest = json.loads(path.read_text(encoding="utf-8"))
        manifest["files"].append({"name": name, "role": "optional"})
        path.write_text(json.dumps(manifest), encoding="utf-8")

    def cli(self, *arguments):
        return subprocess.run([sys.executable, "-B", str(SCRIPT), *map(str, arguments)],
                              capture_output=True, timeout=30, check=False)

    def codes(self, report):
        return [issue["code"] for issue in report["issues"]]

    def snapshot(self, folder):
        return {str(path.relative_to(folder)): hashlib.sha256(path.read_bytes()).hexdigest()
                for path in folder.rglob("*") if path.is_file()}

    def test_batch_covers_all_modes_in_input_order(self):
        folders = [self.bundle(mode) for mode in ("single", "beforeAfter", "variants")]
        result = self.cli(*folders, "--json")
        self.assertEqual((result.returncode, result.stderr), (0, b""))
        report = json.loads(result.stdout)
        self.assertEqual(report["batchReportVersion"], "1.0")
        self.assertTrue(report["valid"])
        self.assertTrue(report["policyPassed"])
        self.assertEqual([item["folder"] for item in report["results"]], list(map(str, folders)))
        self.assertEqual([item["report"]["mode"] for item in report["results"]], ["single", "beforeAfter", "variants"])
        self.assertEqual(report["summary"], {"total": 3, "valid": 3, "invalid": 0,
                                            "withWarnings": 0, "policyPassed": 3, "policyFailed": 0})
        self.assertNotIn("policy", report)

    def test_batch_continues_after_missing_and_invalid_folders(self):
        good = self.bundle()
        broken = self.bundle()
        (broken / "annotations.json").write_text("{", encoding="utf-8")
        folders = [self.root / "missing", broken, good]
        result = self.cli(*folders, "--json")
        self.assertEqual((result.returncode, result.stderr), (1, b""))
        report = json.loads(result.stdout)
        self.assertFalse(report["valid"])
        self.assertFalse(report["policyPassed"])
        self.assertEqual(report["summary"]["invalid"], 2)
        self.assertEqual([item["report"]["valid"] for item in report["results"]], [False, False, True])

    def test_single_default_report_has_legacy_shape_and_does_not_inspect_png(self):
        folder = self.bundle()
        with patch("png_validation.inspect_png", side_effect=AssertionError("PNG must be opt-in")):
            report = validate_export(folder)
        self.assertTrue(report["valid"])
        self.assertEqual(list(report), ["reportVersion", "valid", "mode", "counts", "issues", "limitations"])
        self.assertEqual(report["reportVersion"], "1.0")
        self.assertIn("PNG format and decoding are not checked", " ".join(report["limitations"]))
        result = self.cli(folder, "--json")
        self.assertEqual((result.returncode, result.stderr), (0, b""))
        self.assertEqual(json.loads(result.stdout), report)

    def test_strict_warnings_preserve_valid_and_severity(self):
        folder = self.bundle("variants", legacy=True)
        default = self.cli(folder, "--json")
        strict = self.cli(folder, "--json", "--strict")
        self.assertEqual((default.returncode, strict.returncode), (0, 1))
        before, after = json.loads(default.stdout), json.loads(strict.stdout)
        self.assertTrue(after["valid"])
        self.assertEqual(after.pop("policy"), {"warningsAsErrors": True, "passed": False})
        self.assertEqual(before, after)
        self.assertEqual(after["issues"][0]["severity"], "warning")
        text = self.cli(folder, "--strict")
        self.assertEqual(text.returncode, 1)
        self.assertIn(b"Policy: FAIL", text.stdout)
        self.assertEqual(default.stderr + strict.stderr + text.stderr, b"")

    def test_strict_clean_error_and_batch_policy(self):
        clean = self.bundle()
        warning = self.bundle("variants", legacy=True)
        for folder, expected in ((clean, True), (self.root / "missing", False)):
            result = self.cli(folder, "--strict", "--json")
            report = json.loads(result.stdout)
            self.assertEqual(result.returncode, 0 if expected else 1)
            self.assertEqual(report["policy"]["passed"], expected)
        result = self.cli(clean, warning, "--json", "--strict")
        report = json.loads(result.stdout)
        self.assertEqual(result.returncode, 1)
        self.assertTrue(report["valid"])
        self.assertFalse(report["policyPassed"])
        self.assertEqual(report["summary"]["withWarnings"], 1)
        self.assertEqual(report["summary"]["policyFailed"], 1)
        self.assertEqual([item["report"]["policy"]["passed"] for item in report["results"]], [True, False])

    def test_batch_preserves_duplicates_unicode_spaces_and_escaped_controls(self):
        folder = self.bundle(name="画面 with spaces \x1b[31m")
        result = self.cli(folder, folder, "--json")
        self.assertEqual((result.returncode, result.stderr), (0, b""))
        report = json.loads(result.stdout)
        self.assertEqual([item["folder"] for item in report["results"]], [str(folder), str(folder)])
        self.assertEqual(report["results"][0], report["results"][1])
        self.assertNotIn(b"\x1b", result.stdout)
        text = self.cli(folder, folder)
        self.assertEqual(text.returncode, 0)
        self.assertNotIn(b"\x1b", text.stdout)
        self.assertEqual(text.stdout.count(b"Folder: "), 2)

    def test_batch_argument_limit_is_checked_before_reading(self):
        stdout, stderr = io.StringIO(), io.StringIO()
        with patch("validate_export.Validator.run") as run, redirect_stdout(stdout), redirect_stderr(stderr):
            with self.assertRaises(SystemExit) as raised:
                main(["unused"] * 33 + ["--json"])
        self.assertEqual(raised.exception.code, 2)
        run.assert_not_called()
        self.assertEqual(stdout.getvalue(), "")
        self.assertIn("at most 32", stderr.getvalue())
        folder = self.bundle()
        result = self.cli(*([folder] * 32), "--json")
        self.assertEqual(result.returncode, 0)
        self.assertEqual(json.loads(result.stdout)["summary"]["total"], 32)

    def test_batch_bounds_diagnostic_fields_without_changing_single(self):
        folder = self.bundle()
        path = folder / "annotations.json"
        payload = json.loads(path.read_text())
        payload["annotations"][0]["id"] = "A" + "x" * 6000
        path.write_text(json.dumps(payload), encoding="utf-8")
        self.add_entry(folder, "x" * 6000 + ".png")
        single = validate_export(folder)
        self.assertTrue(any(len(issue["path"]) > 2048 for issue in single["issues"]))
        self.assertTrue(any(len(issue["message"]) > 2048 for issue in single["issues"]))
        result = self.cli(folder, folder, "--json")
        self.assertEqual(result.returncode, 1)
        for item in json.loads(result.stdout)["results"]:
            issues = item["report"]["issues"]
            self.assertTrue(any("[truncated]" in issue["path"] for issue in issues))
            self.assertTrue(any("[truncated]" in issue["message"] for issue in issues))
            for issue in issues:
                self.assertLessEqual(len(issue["path"]), 2048)
                self.assertLessEqual(len(issue["message"]), 2048)

    def test_batch_is_deterministic_read_only_and_can_retry(self):
        good, bad = self.bundle(), self.bundle()
        (bad / "instructions.md").write_bytes(b"")
        before = self.snapshot(self.root)
        first = self.cli(good, bad, "--json")
        self.assertEqual(first.returncode, 1)
        self.assertEqual(first.stdout, self.cli(good, bad, "--json").stdout)
        self.assertEqual(before, self.snapshot(self.root))
        (bad / "instructions.md").write_text("repaired input", encoding="utf-8")
        self.assertEqual(self.cli(good, bad, "--json").returncode, 0)

    def test_interrupt_emits_no_completed_report_and_closes_file_descriptors(self):
        folder = self.bundle(png=True)
        opened = []
        original_open = os.open

        def track_open(*args, **kwargs):
            fd = original_open(*args, **kwargs)
            opened.append(fd)
            return fd

        stdout, stderr = io.StringIO(), io.StringIO()
        with patch("validate_export.os.open", side_effect=track_open), \
                patch("png_validation.inspect_png", side_effect=KeyboardInterrupt), \
                redirect_stdout(stdout), redirect_stderr(stderr):
            result = main([str(folder), str(folder), "--json", "--check-images"])
        self.assertEqual(result, 130)
        self.assertEqual(stdout.getvalue(), "")
        self.assertIn("interrupted", stderr.getvalue())
        self.assertTrue(opened)
        for fd in set(opened):
            with self.assertRaises(OSError):
                os.fstat(fd)

    def test_normal_and_failed_batch_close_file_descriptors(self):
        good, bad = self.bundle(png=True), self.bundle(png=True)
        (bad / "annotated.png").write_bytes(b"broken")
        opened = []
        original_open = os.open

        def track_open(*args, **kwargs):
            fd = original_open(*args, **kwargs)
            opened.append(fd)
            return fd

        with patch("validate_export.os.open", side_effect=track_open), redirect_stdout(io.StringIO()):
            self.assertEqual(main([str(good), str(bad), "--check-images", "--json"]), 1)
        for fd in set(opened):
            with self.assertRaises(OSError):
                os.fstat(fd)

    def test_png_checks_cover_all_modes_without_comparing_source_dimensions(self):
        folders = [self.bundle(mode, png=True) for mode in ("single", "beforeAfter", "variants")]
        for folder in folders:
            report = validate_export(folder, check_images=True)
            self.assertTrue(report["valid"], report)
            self.assertEqual(report["imageChecks"]["checkedFiles"], 1)
            self.assertEqual(report["imageChecks"]["files"][0]["width"], 2)
            self.assertEqual(report["imageChecks"]["files"][0]["height"], 1)
            self.assertEqual(report["imageChecks"]["decodedBytesCharged"], 9)
        result = self.cli(*folders, "--json", "--check-images", "--strict")
        self.assertEqual((result.returncode, result.stderr), (0, b""))
        self.assertTrue(json.loads(result.stdout)["policyPassed"])

    def test_png_checks_accept_the_committed_production_export(self):
        folder = REPOSITORY / "artifacts/promo/assets/export"
        before = self.snapshot(folder)
        report = validate_export(folder, check_images=True)
        self.assertTrue(report["valid"], report["issues"])
        checks = report["imageChecks"]
        self.assertEqual(checks["checkedFiles"], 1)
        self.assertEqual((checks["files"][0]["width"], checks["files"][0]["height"]), (2600, 2748))
        self.assertEqual(checks["bytesRead"], (folder / "annotated.png").stat().st_size)
        self.assertEqual(before, self.snapshot(folder))

    def test_png_checks_include_declared_optional_images_and_source_directory(self):
        folder = self.bundle(png=True)
        for filename in ("human_annotated.png", "source-images/"):
            self.add_entry(folder, filename)
        (folder / "human_annotated.png").write_bytes(static_png(3, 2))
        (folder / "source-images").mkdir()
        (folder / "source-images/source.PNG").write_bytes(static_png(4, 3))
        (folder / "source-images/notes.txt").write_text("not PNG", encoding="utf-8")
        (folder / "undeclared.png").write_bytes(b"not inspected")
        report = validate_export(folder, check_images=True)
        self.assertTrue(report["valid"], report)
        self.assertEqual([item["path"] for item in report["imageChecks"]["files"]],
                         ["annotated.png", "human_annotated.png", "source-images/source.PNG"])

    def test_png_aliases_are_checked_once_for_symlinks_and_hardlinks(self):
        from png_validation import inspect_png
        folder = self.bundle(png=True)
        (folder / "alias.png").symlink_to("annotated.png")
        os.link(folder / "annotated.png", folder / "hardlink.png")
        self.add_entry(folder, "alias.png")
        self.add_entry(folder, "hardlink.png")
        with patch("png_validation.inspect_png", wraps=inspect_png) as inspect:
            report = validate_export(folder, check_images=True)
        self.assertTrue(report["valid"], report)
        self.assertEqual(inspect.call_count, 1)
        self.assertEqual(report["imageChecks"]["checkedFiles"], 1)
        self.assertEqual(report["imageChecks"]["aliasesSkipped"], 2)

    def test_png_inspection_does_not_follow_external_links_or_open_fifo(self):
        outside = self.root / "outside.png"
        outside.write_bytes(static_png())
        for kind in ("symlink", "fifo"):
            with self.subTest(kind=kind):
                folder = self.bundle(png=True)
                image = folder / "annotated.png"
                image.unlink()
                if kind == "symlink":
                    image.symlink_to(outside)
                else:
                    os.mkfifo(image)
                with patch("png_validation.inspect_png", side_effect=AssertionError("unsafe input")):
                    report = validate_export(folder, check_images=True)
                self.assertFalse(report["valid"])
                self.assertIn("unsafe_path" if kind == "symlink" else "invalid_file_type", self.codes(report))
                self.assertEqual(report["imageChecks"]["checkedFiles"], 0)
                self.assertEqual(report["imageChecks"]["failedFiles"], 1)

    def test_missing_and_empty_png_entries_are_counted_as_failed(self):
        for empty in (True, False):
            with self.subTest(empty=empty):
                folder = self.bundle(png=True)
                image = folder / "annotated.png"
                if empty:
                    image.write_bytes(b"")
                else:
                    image.unlink()
                report = validate_export(folder, check_images=True)
                self.assertFalse(report["valid"])
                self.assertEqual(report["imageChecks"]["failedFiles"], 1)
                self.assertEqual(report["imageChecks"]["checkedFiles"], 0)
                self.assertIn("empty_file" if empty else "unreadable_file", self.codes(report))

    def test_png_read_error_is_counted_once(self):
        from png_validation import PNGValidationError
        folder = self.bundle(png=True)
        error = PNGValidationError("unreadable_file", "Cannot read PNG stream.")
        error.bytes_read = 8
        with patch("png_validation.inspect_png", side_effect=error):
            report = validate_export(folder, check_images=True)
        self.assertFalse(report["valid"])
        self.assertEqual(report["imageChecks"]["failedFiles"], 1)
        self.assertEqual(report["imageChecks"]["bytesRead"], 8)
        self.assertEqual(self.codes(report).count("unreadable_file"), 1)

    def test_png_failure_reports_file_and_repair_can_be_retried(self):
        folder = self.bundle(png=True)
        image = folder / "annotated.png"
        image.write_bytes(static_png()[:-1] + b"\x00")  # Break IEND's CRC after decoding the raster.
        before = self.snapshot(folder)
        result = self.cli(folder, "--json", "--check-images")
        report = json.loads(result.stdout)
        self.assertEqual((result.returncode, result.stderr), (1, b""))
        self.assertEqual(report["issues"][0]["path"], "annotated.png")
        self.assertEqual(report["imageChecks"]["failedFiles"], 1)
        self.assertEqual(report["imageChecks"]["checkedFiles"], 0)
        self.assertEqual(before, self.snapshot(folder))
        image.write_bytes(static_png())
        self.assertEqual(self.cli(folder, "--check-images").returncode, 0)

    def test_png_count_and_byte_budgets_report_unchecked_images(self):
        folder = self.bundle(png=True)
        self.add_entry(folder, "second.png")
        (folder / "second.png").write_bytes(static_png())
        for variable, limit in (("MAX_IMAGE_FILES", 1), ("MAX_IMAGE_TOTAL_BYTES", len(static_png()) * 2 - 1)):
            with self.subTest(variable=variable), patch("validate_export." + variable, limit):
                report = validate_export(folder, check_images=True)
                self.assertFalse(report["valid"])
                self.assertIn("resource_limit", self.codes(report))
                self.assertEqual(report["imageChecks"]["checkedFiles"], 1)
                self.assertEqual(report["imageChecks"]["skippedFiles"], 1)
                self.assertEqual(report["imageChecks"]["bytesRead"], len(static_png()))

    def test_failed_png_consumes_decoded_and_file_budgets(self):
        from png_validation import inspect_png
        folder = self.bundle(png=True)
        (folder / "annotated.png").write_bytes(static_png()[:-1] + b"\x00")
        self.add_entry(folder, "second.png")
        (folder / "second.png").write_bytes(static_png())
        for variable, limit in (("MAX_IMAGE_TOTAL_DECODED_BYTES", 9),
                                ("MAX_IMAGE_TOTAL_BYTES", len(static_png()) * 2 - 1)):
            with self.subTest(variable=variable), patch("validate_export." + variable, limit), \
                    patch("png_validation.inspect_png", wraps=inspect_png) as inspect:
                report = validate_export(folder, check_images=True)
                self.assertFalse(report["valid"])
                self.assertEqual(report["imageChecks"]["failedFiles"], 1)
                self.assertEqual(report["imageChecks"]["skippedFiles"], 1)
                self.assertEqual(report["imageChecks"]["decodedBytesCharged"], 9)
                self.assertEqual(inspect.call_count, 1)

    def test_batch_image_failure_does_not_skip_later_valid_images(self):
        broken, valid = self.bundle(), self.bundle(png=True)
        result = self.cli(broken, valid, "--json", "--check-images")
        report = json.loads(result.stdout)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(report["summary"]["invalid"], 1)
        self.assertEqual(report["results"][0]["report"]["imageChecks"]["failedFiles"], 1)
        self.assertEqual(report["results"][1]["report"]["imageChecks"]["checkedFiles"], 1)

    def test_json_reads_use_bounded_chunks_and_accept_exact_limit_only(self):
        folder = self.bundle()
        path = folder / "annotations.json"
        payload = path.read_bytes()
        path.write_bytes(payload + b" " * (MAX_JSON_BYTES - len(payload)))
        requests = []
        original_fdopen = os.fdopen

        class RecordingStream:
            def __init__(self, stream):
                self.stream = stream

            def __enter__(self):
                return self

            def __exit__(self, *args):
                return self.stream.__exit__(*args)

            def read(self, size):
                requests.append(size)
                return self.stream.read(size)

        with patch("validate_export.os.fdopen", side_effect=lambda *a, **k: RecordingStream(original_fdopen(*a, **k))):
            self.assertTrue(validate_export(folder)["valid"])
        self.assertLessEqual(max(requests), JSON_READ_BYTES)
        self.assertIn(1, requests)  # EOF probe after a JSON exactly at the size limit.
        with path.open("ab") as stream:
            stream.write(b" ")
        report = validate_export(folder)
        self.assertFalse(report["valid"])
        self.assertIn("resource_limit", self.codes(report))

    def test_json_growing_beyond_stat_size_is_not_truncated_to_a_valid_prefix(self):
        folder = self.bundle()
        path = folder / "annotations.json"
        payload = path.read_bytes()
        original_open = Validator.open_entry

        def stale_size(validator, name, directory=False):
            fd, info = original_open(validator, name, directory)
            if name == "annotations.json":
                fields = list(info)
                fields[6] = len(payload)
                info = os.stat_result(fields)
            return fd, info

        for suffix, code in ((b" trailing junk", "invalid_json"),
                             (b" " * (MAX_JSON_BYTES - len(payload) + 1), "resource_limit")):
            with self.subTest(code=code):
                path.write_bytes(payload + suffix)
                with patch.object(Validator, "open_entry", stale_size):
                    report = validate_export(folder)
                self.assertFalse(report["valid"])
                self.assertIn(code, self.codes(report))


if __name__ == "__main__":
    unittest.main()
