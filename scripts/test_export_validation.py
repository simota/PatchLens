"""Synthetic export bundles plus a committed production export exercise the read-only CLI."""

from copy import deepcopy
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import tracemalloc
import unittest
from unittest.mock import patch

from validate_export import CORE_FILES, MAX_JSON_BYTES, validate_export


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


if __name__ == "__main__":
    unittest.main()
