"""Exercise explicit source-image mappings through validation and offline review.

All images and export bundles are synthetic. The legacy production export also
checks that existing saved review fingerprints remain usable without migration.
"""

import base64
from copy import deepcopy
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import review_export
import validate_export as validation
from review_export import ReviewError, build_review_data, render_html, write_review
from review_test_fixtures import add_context, make_review_bundle, snapshot, write_documents
from test_png_validation import chunk


REPOSITORY = Path(__file__).resolve().parents[1]


def declare_sources(manifest, payload):
    if payload["mode"] == "variants":
        descriptors = [("variant", variant["key"], "variant-" + variant["key"] + ".png",
                        variant["imageWidth"], variant["imageHeight"])
                       for variant in payload["variants"]]
    elif payload["mode"] == "beforeAfter":
        descriptors = [("role", "before", "before.png", 64, 48),
                       ("role", "after", "after.png", 80, 60)]
    else:
        descriptors = [("role", "source", "source.png", payload["imageWidth"], payload["imageHeight"])]
    manifest["sourceImages"] = [dict(imageRef=dict(kind=kind, value=value),
                                     file="source-images/" + filename, width=width, height=height)
                                for kind, value, filename, width, height in descriptors]


class SourceImageMappingTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="patchlens-source-map-", dir=Path.cwd())
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.serial = 0

    def bundle(self, mode="single", *, sources=True):
        self.serial += 1
        folder, manifest, payload = make_review_bundle(self.root, mode, name=f"export-{self.serial}", sources=sources)
        if sources:
            declare_sources(manifest, payload)
        else:
            manifest["sourceImages"] = []
        write_documents(folder, manifest, payload)
        return folder, manifest, payload

    def panels(self, model):
        return {panel["id"]: panel for panel in model["panels"]}

    def invalid(self, folder, *codes):
        before = snapshot(folder)
        report = validation.validate_export(folder)
        self.assertFalse(report["valid"], report)
        actual = {issue["code"] for issue in report["issues"]}
        for code in codes:
            self.assertIn(code, actual, report)
        with self.assertRaises(ReviewError):
            build_review_data(folder)
        self.assertEqual(snapshot(folder), before)
        return report

    def rename_variants(self, folder, manifest, payload, keys, filenames):
        values = dict(zip(("web", "app"), keys))
        for variant in payload["variants"]:
            variant["key"] = values[variant["key"]]
            variant["label"] = "同じ表示名"
        for annotation in payload["annotations"]:
            for field in ("variantRects", "variantInstructions"):
                for entry in annotation[field]:
                    entry["variantKey"] = values[entry["variantKey"]]
        for correspondence in payload.get("correspondences", []):
            for endpoint in ("reference", "target"):
                reference = correspondence[endpoint]["imageRef"]
                reference["value"] = values[reference["value"]]
        images = [(folder / entry["file"]).read_bytes() for entry in manifest["sourceImages"]]
        for entry in manifest["sourceImages"]:
            (folder / entry["file"]).unlink()
        for entry, key, filename, image in zip(manifest["sourceImages"], keys, filenames, images):
            entry["imageRef"]["value"] = key
            entry["file"] = "source-images/" + filename
            (folder / entry["file"]).write_bytes(image)
        write_documents(folder, manifest, payload)

    def test_seven_required_mapping_scenarios_preserve_the_correct_images_and_contract(self):
        cases = [
            ("single", None, None),
            ("beforeAfter", None, None),
            ("variants", ("web", "app"), ("web-copy.png", "app-copy.png")),
            ("variants", ("ウェブ版", "アプリ版"), ("variant-ウェブ版.png", "variant-アプリ版.png")),
            ("variants", ("web/desktop", "app phone"), ("variant-web-desktop.png", "variant-app-phone.png")),
            ("variants", ("a.b", "a-b"), ("variant-a-b.png", "variant-a-b-2.png")),
            ("variants", ("Web", "web"), ("variant-Web.png", "variant-web-2.png")),
        ]
        for mode, keys, filenames in cases:
            with self.subTest(mode=mode, keys=keys):
                folder, manifest, payload = self.bundle(mode)
                add_context(manifest, payload)
                if keys is not None:
                    self.rename_variants(folder, manifest, payload, keys, filenames)
                else:
                    write_documents(folder, manifest, payload)
                before = snapshot(folder)
                report = validation.validate_export(folder, check_images=True, check_instructions=True,
                                                      check_inventory=True)
                self.assertTrue(report["valid"], report)
                self.assertEqual(report["issues"], [])
                model = build_review_data(folder)
                panels = self.panels(model)
                for source in manifest["sourceImages"]:
                    ref = source["imageRef"]
                    panel = panels[ref["kind"] + ":" + ref["value"]]
                    self.assertEqual(panel["filename"], source["file"])
                    self.assertEqual((panel["width"], panel["height"]), (source["width"], source["height"]))
                    self.assertEqual(base64.b64decode(panel["src"].split(",", 1)[1]),
                                     (folder / source["file"]).read_bytes())
                    self.assertIsNone(panel["unavailableReason"])
                self.assertEqual([item["data"] for item in model["items"] if item["kind"] == "annotation"],
                                 payload["annotations"])
                self.assertEqual(model["relations"], payload["relations"])
                self.assertEqual(model["excludedAnnotations"], payload["excludedAnnotations"])
                self.assertEqual(snapshot(folder), before)

    def test_mapping_array_order_does_not_change_reference_or_image_selection(self):
        folder, manifest, payload = self.bundle("beforeAfter")
        baseline = build_review_data(folder)
        manifest["sourceImages"].reverse()
        write_documents(folder, manifest, payload)
        changed = build_review_data(folder)
        self.assertEqual(changed["panels"], baseline["panels"])
        self.assertEqual(changed["items"], baseline["items"])
        self.assertNotEqual(changed["bundleFingerprint"], baseline["bundleFingerprint"])

    def test_explicit_mapping_wins_over_an_available_conventional_filename(self):
        folder, manifest, payload = self.bundle("beforeAfter")
        # Both conventional files remain valid; the correspondence is intentionally reversed.
        before, after = manifest["sourceImages"]
        before.update(file="source-images/after.png", width=80, height=60)
        after.update(file="source-images/before.png", width=64, height=48)
        write_documents(folder, manifest, payload)
        panels = self.panels(build_review_data(folder))
        self.assertEqual(panels["role:before"]["filename"], "source-images/after.png")
        self.assertEqual(panels["role:after"]["filename"], "source-images/before.png")
        self.assertEqual((panels["role:before"]["width"], panels["role:after"]["width"]), (80, 64))

    def test_empty_mapping_never_guesses_from_existing_images_in_any_mode(self):
        for mode in ("single", "beforeAfter", "variants"):
            with self.subTest(mode=mode):
                folder, manifest, payload = self.bundle(mode)
                manifest["sourceImages"] = []
                write_documents(folder, manifest, payload)
                self.assertTrue(validation.validate_export(folder)["valid"])
                model = build_review_data(folder)
                self.assertTrue(model["overview"]["src"])
                self.assertTrue(all(panel["src"] is None and panel["unavailableReason"] for panel in model["panels"]))
                self.assertEqual({warning["code"] for warning in model["warnings"]}, {"source_image_not_mapped"})

    def test_source_images_off_and_empty_mapping_keep_textual_review(self):
        for mode in ("single", "beforeAfter", "variants"):
            with self.subTest(mode=mode):
                folder, _, payload = self.bundle(mode, sources=False)
                before = snapshot(folder)
                model = build_review_data(folder)
                self.assertEqual(len(model["items"]), len(payload["annotations"]))
                self.assertTrue(all(panel["src"] is None for panel in model["panels"]))
                self.assertEqual({warning["code"] for warning in model["warnings"]}, {"source_images_not_included"})
                self.assertEqual(snapshot(folder), before)

    def test_partial_mapping_does_not_read_or_embed_an_unmapped_legacy_image(self):
        folder, manifest, payload = self.bundle("variants")
        manifest["sourceImages"] = manifest["sourceImages"][:1]
        write_documents(folder, manifest, payload)
        unreferenced = folder / "source-images/variant-app.png"
        unreferenced.write_bytes(b"not an image; must not be embedded by a filename fallback")
        baseline = build_review_data(folder)
        panels = self.panels(baseline)
        self.assertTrue(panels["variant:web"]["src"])
        self.assertIsNone(panels["variant:app"]["src"])
        self.assertIn("source_image_not_mapped", [warning["code"] for warning in baseline["warnings"]])
        unreferenced.write_bytes(b"another deliberately unreadable PNG body")
        self.assertEqual(build_review_data(folder)["bundleFingerprint"], baseline["bundleFingerprint"])
        self.assertNotIn("deliberately unreadable", render_html(baseline))

    def test_missing_explicit_file_is_a_contract_error_not_a_filename_fallback(self):
        folder, manifest, payload = self.bundle()
        manifest["sourceImages"][0]["file"] = "source-images/missing.png"
        write_documents(folder, manifest, payload)
        self.invalid(folder, "invalid_source_image_file")
        destination = self.root / "must-not-exist.html"
        with self.assertRaises(ReviewError):
            write_review(folder, destination)
        self.assertFalse(destination.exists())

    def test_nonempty_mapping_requires_the_source_directory_declaration(self):
        folder, manifest, payload = self.bundle()
        manifest["files"] = [entry for entry in manifest["files"] if entry["name"] != "source-images/"]
        write_documents(folder, manifest, payload)
        self.invalid(folder, "undeclared_source_images")

    def test_mapping_dimensions_must_agree_with_annotation_metadata(self):
        for mode in ("single", "variants"):
            for dimension in ("width", "height"):
                with self.subTest(mode=mode, dimension=dimension):
                    folder, manifest, payload = self.bundle(mode)
                    manifest["sourceImages"][0][dimension] += 1
                    write_documents(folder, manifest, payload)
                    self.invalid(folder, "source_image_dimension_mismatch")

    def test_png_dimensions_are_checked_opt_in_and_review_falls_back_without_wrong_overlay(self):
        folder, manifest, payload = self.bundle("beforeAfter")
        manifest["sourceImages"][0]["width"] += 1
        write_documents(folder, manifest, payload)
        before = snapshot(folder)
        default = validation.validate_export(folder)
        self.assertTrue(default["valid"], default)
        self.assertNotIn("imageChecks", default)
        inspected = validation.validate_export(folder, check_images=True)
        self.assertFalse(inspected["valid"])
        self.assertIn("source_image_dimension_mismatch", [issue["code"] for issue in inspected["issues"]])
        self.assertEqual(inspected["imageChecks"]["checkedFiles"], 3)
        self.assertEqual(inspected["imageChecks"]["aliasesSkipped"], 0, "Mapping metadata must not trigger another PNG decode")
        model = build_review_data(folder)
        panels = self.panels(model)
        self.assertIsNone(panels["role:before"]["src"])
        self.assertIsNone(panels["role:before"]["filename"])
        self.assertTrue(panels["role:after"]["src"])
        self.assertIn("source_dimension_mismatch", [warning["code"] for warning in model["warnings"]])
        self.assertEqual(model["items"][0]["data"], payload["annotations"][0])
        self.assertEqual(snapshot(folder), before)

    def test_hardlinked_images_reuse_png_metadata_but_keep_each_explicit_reference(self):
        folder, manifest, payload = self.bundle("beforeAfter")
        before = folder / "source-images/before.png"
        before.unlink()
        os.link(folder / "source-images/after.png", before)
        manifest["sourceImages"][0].update(width=80, height=60)
        write_documents(folder, manifest, payload)
        report = validation.validate_export(folder, check_images=True)
        self.assertTrue(report["valid"], report)
        self.assertEqual(report["imageChecks"]["checkedFiles"], 2)
        self.assertEqual(report["imageChecks"]["aliasesSkipped"], 1)
        model = build_review_data(folder)
        self.assertEqual(len(model["panels"]), 2)
        self.assertTrue(all(panel["src"] for panel in model["panels"]))
        manifest["sourceImages"][0]["width"] = 64
        write_documents(folder, manifest, payload)
        self.assertFalse(validation.validate_export(folder, check_images=True)["valid"])

    def test_exif_mapped_sources_keep_the_existing_orientation_safety_fallback(self):
        exif = bytes.fromhex("49492a0008000000010012010300010000000600000000000000")
        for mode in ("single", "beforeAfter", "variants"):
            with self.subTest(mode=mode):
                folder, manifest, _ = self.bundle(mode)
                source = manifest["sourceImages"][0]
                path = folder / source["file"]
                raw = path.read_bytes()
                path.write_bytes(raw[:33] + chunk(b"eXIf", exif) + raw[33:])
                self.assertTrue(validation.validate_export(folder, check_images=True)["valid"])
                model = build_review_data(folder)
                panel_id = source["imageRef"]["kind"] + ":" + source["imageRef"]["value"]
                self.assertIsNone(self.panels(model)[panel_id]["src"])
                self.assertIn("EXIF", self.panels(model)[panel_id]["unavailableReason"])
                self.assertEqual([warning["path"] for warning in model["warnings"]
                                  if warning["code"] == "source_orientation_unverified"], [panel_id])

    def test_malformed_mappings_fail_atomically(self):
        mutations = [
            lambda m: m.update(sourceImages=None),
            lambda m: m.update(sourceImages={}),
            lambda m: m.update(sourceImages=False),
            lambda m: m.update(sourceImages=[None]),
            lambda m: m["sourceImages"][0].update(imageRef=[]),
            lambda m: m["sourceImages"][0].update(imageRef={"kind": "role"}),
            lambda m: m["sourceImages"][0].update(imageRef={"kind": "role", "value": ["source"]}),
            lambda m: m["sourceImages"][0].update(imageRef={"kind": "role", "value": "source", "unknown": True}),
            lambda m: m["sourceImages"][0].update(unknown="must be rejected"),
            lambda m: m["sourceImages"][0].update(file=42),
            lambda m: m["sourceImages"][0].pop("file"),
            lambda m: m["sourceImages"][0].pop("width"),
            lambda m: m["sourceImages"][0].pop("height"),
        ]
        for mutation in mutations:
            with self.subTest(mutation=mutation):
                folder, manifest, payload = self.bundle()
                mutation(manifest)
                write_documents(folder, manifest, payload)
                self.invalid(folder)

    def test_invalid_dimension_types_and_ranges_are_rejected(self):
        for value in (None, True, False, "64", 0, -1, 64.5, 2 ** 63, float("inf"), float("nan")):
            with self.subTest(value=value):
                folder, manifest, payload = self.bundle()
                manifest["sourceImages"][0]["width"] = value
                write_documents(folder, manifest, payload)
                self.invalid(folder)

    def test_mode_mismatches_and_unknown_image_references_are_rejected(self):
        for mode, reference in (
                ("single", {"kind": "role", "value": "before"}),
                ("single", {"kind": "variant", "value": "source"}),
                ("beforeAfter", {"kind": "role", "value": "source"}),
                ("variants", {"kind": "role", "value": "web"}),
                ("variants", {"kind": "variant", "value": "absent"}),
                ("single", {"kind": "future", "value": "source"})):
            with self.subTest(mode=mode, reference=reference):
                folder, manifest, payload = self.bundle(mode)
                manifest["sourceImages"][0]["imageRef"] = reference
                write_documents(folder, manifest, payload)
                self.invalid(folder, "missing_image_reference")

    def test_explicit_variant_mapping_requires_known_variant_metadata(self):
        folder, manifest, payload = self.bundle("variants")
        payload.pop("variants")
        write_documents(folder, manifest, payload)
        self.invalid(folder, "missing_image_reference")

    def test_duplicate_references_and_casefolded_filenames_are_rejected(self):
        folder, manifest, payload = self.bundle("beforeAfter")
        manifest["sourceImages"].append(deepcopy(manifest["sourceImages"][0]))
        write_documents(folder, manifest, payload)
        self.invalid(folder, "duplicate_source_image_reference", "duplicate_source_image_file")
        for first, second in (("same.png", "same.png"), ("before.png", "BEFORE.png"),
                              ("Straße.png", "STRASSE.png"), ("σ.png", "ς.png")):
            with self.subTest(first=first, second=second):
                folder, manifest, payload = self.bundle("beforeAfter")
                manifest["sourceImages"][0]["file"] = "source-images/" + first
                manifest["sourceImages"][1]["file"] = "source-images/" + second
                write_documents(folder, manifest, payload)
                self.invalid(folder, "duplicate_source_image_file")

    def test_paths_cannot_escape_read_remote_locations_or_target_other_export_files(self):
        paths = ["../outside.png", "/absolute.png", "source-images/../annotated.png", "annotated.png",
                 "source-images/sub/file.png", "source-images//file.png", "source-images/./file.png",
                 "source-images/evil\\file.png", "source-images/line\nbreak.png", "source-images/nul\x00.png",
                 "source-images/del\x7f.png", "source-images/", "source-images/source.jpg",
                 "file:///private.png", "https://example.invalid/private.png", "C:\\private.png"]
        for filename in paths:
            with self.subTest(filename=filename):
                folder, manifest, payload = self.bundle()
                manifest["sourceImages"][0]["file"] = filename
                write_documents(folder, manifest, payload)
                self.invalid(folder, "unsafe_source_image_path")

    def test_links_and_special_files_cannot_supply_explicit_mappings(self):
        for kind in ("internal-file-link", "external-file-link", "internal-directory-link", "external-directory-link", "fifo", "directory"):
            with self.subTest(kind=kind):
                folder, _, _ = self.bundle()
                path = folder / "source-images/source.png"
                if kind.endswith("directory-link"):
                    directory = folder / "source-images"
                    moved = folder / "other-images" if kind.startswith("internal") else self.root / f"outside-{self.serial}"
                    directory.rename(moved)
                    directory.symlink_to(moved, target_is_directory=True)
                elif kind.endswith("file-link"):
                    target = path.with_name("other.png") if kind.startswith("internal") else self.root / f"outside-{self.serial}.png"
                    path.rename(target)
                    path.symlink_to(target)
                else:
                    path.unlink()
                    os.mkfifo(path) if kind == "fifo" else path.mkdir()
                self.invalid(folder, "invalid_source_image_file")

    def test_resource_limit_and_corrupt_png_do_not_poison_a_later_retry(self):
        folder, manifest, payload = self.bundle()
        manifest["sourceImages"].append(deepcopy(manifest["sourceImages"][0]))
        write_documents(folder, manifest, payload)
        with patch.object(validation, "MAX_DIRECTORY_ENTRIES", 1):
            report = self.invalid(folder, "resource_limit")
            self.assertTrue(any(issue["code"] == "resource_limit" and issue["path"] == "manifest.json.sourceImages"
                                for issue in report["issues"]))
        manifest["sourceImages"].pop()
        write_documents(folder, manifest, payload)
        source = folder / manifest["sourceImages"][0]["file"]
        original = source.read_bytes()
        source.write_bytes(original[:-1])
        with self.assertRaises(ReviewError):
            build_review_data(folder)
        self.assertFalse(validation.validate_export(folder, check_images=True)["valid"])
        source.write_bytes(original)
        self.assertTrue(self.panels(build_review_data(folder))["role:source"]["src"])
        with patch.object(review_export, "MAX_IMAGE_TOTAL_BYTES", 1):
            with self.assertRaises(ReviewError):
                build_review_data(folder)
        self.assertTrue(self.panels(build_review_data(folder))["role:source"]["src"])

    def test_legacy_fingerprints_and_safe_filename_fallback_are_unchanged(self):
        example = json.loads((REPOSITORY / "docs/examples/review_session.json").read_text())
        self.assertEqual(build_review_data(REPOSITORY / "artifacts/promo/assets/export")["bundleFingerprint"],
                         example["bundleFingerprint"])
        for mode in ("single", "beforeAfter", "variants"):
            with self.subTest(mode=mode):
                folder, manifest, payload = self.bundle(mode)
                manifest.pop("sourceImages")
                write_documents(folder, manifest, payload)
                model = build_review_data(folder)
                self.assertTrue(all(panel["src"] for panel in model["panels"]))
                moved = folder.with_name(folder.name + "-moved")
                shutil.move(folder, moved)
                self.assertEqual(build_review_data(moved)["bundleFingerprint"], model["bundleFingerprint"])

    def test_mapped_fingerprint_is_stable_on_move_and_binds_mapping_and_embedded_pngs(self):
        folder, manifest, payload = self.bundle("beforeAfter")
        baseline = build_review_data(folder)
        moved = folder.with_name("relocated")
        shutil.move(folder, moved)
        self.assertEqual(build_review_data(moved)["bundleFingerprint"], baseline["bundleFingerprint"])
        for entry in manifest["sourceImages"]:
            entry["imageRef"]["value"] = "after" if entry["imageRef"]["value"] == "before" else "before"
        write_documents(moved, manifest, payload)
        self.assertNotEqual(build_review_data(moved)["bundleFingerprint"], baseline["bundleFingerprint"])

    def test_cli_combined_checks_and_batch_report_include_mapping_failures(self):
        valid, manifest, payload = self.bundle("variants")
        self.rename_variants(valid, manifest, payload, ("日本語", "app/phone"),
                             ("variant-日本語.png", "variant-app-phone.png"))
        invalid, manifest, payload = self.bundle()
        manifest["sourceImages"][0]["file"] = "../outside.png"
        write_documents(invalid, manifest, payload)
        command = [sys.executable, "-B", str(REPOSITORY / "scripts/validate_export.py")]
        flags = ["--check-images", "--check-instructions", "--check-inventory", "--strict", "--json"]
        success = subprocess.run(command + [str(valid)] + flags, capture_output=True, check=False, timeout=30)
        self.assertEqual((success.returncode, success.stderr), (0, b""))
        self.assertTrue(json.loads(success.stdout)["policy"]["passed"])
        batch = subprocess.run(command + [str(valid), str(invalid)] + flags, capture_output=True, check=False, timeout=30)
        self.assertEqual((batch.returncode, batch.stderr), (1, b""))
        report = json.loads(batch.stdout)
        self.assertEqual((report["summary"]["total"], report["summary"]["valid"], report["summary"]["invalid"]), (2, 1, 1))
        self.assertIn("unsafe_source_image_path", [issue["code"] for issue in report["results"][1]["report"]["issues"]])


if __name__ == "__main__":
    unittest.main()
