"""Exercise the portable review generator through its public API and real CLI.

The browser application's state/import/filter behavior is tested separately;
these tests cover real bundle IO, mapping, safe embedding and output contracts.
"""

import base64
from contextlib import redirect_stderr, redirect_stdout
from copy import deepcopy
import hashlib
from html.parser import HTMLParser
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import review_export
from review_export import ReviewError, build_review_data, main, render_html, write_review
from review_test_fixtures import add_context, make_review_bundle, snapshot, write_documents
from test_export_validation import static_png
from validate_export import validate_export


REPOSITORY = Path(__file__).resolve().parents[1]
SCRIPT = REPOSITORY / "scripts/review_export.py"


class ReviewHTMLParser(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=False)
        self.scripts = []
        self.attributes = []
        self.policy = None
        self.current_script = None

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        self.attributes.append((tag, attrs))
        if tag == "script":
            self.current_script = {"attrs": attrs, "text": ""}
            self.scripts.append(self.current_script)
        if tag == "meta" and attrs.get("http-equiv", "").lower() == "content-security-policy":
            self.policy = attrs.get("content", "")

    def handle_endtag(self, tag):
        if tag == "script":
            self.current_script = None

    def handle_data(self, data):
        if self.current_script is not None:
            self.current_script["text"] += data

    def model(self):
        scripts = [item for item in self.scripts if item["attrs"].get("id") == "review-data"]
        if len(scripts) != 1:
            raise AssertionError("Expected one embedded review model")
        return json.loads(scripts[0]["text"])


class ReviewExportTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="patchlens-review-", dir=Path.cwd())
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.serial = 0

    def bundle(self, mode="single", **options):
        self.serial += 1
        return make_review_bundle(self.root, mode, name=f"export {self.serial}", **options)

    def reject(self, folder):
        with self.assertRaises(ReviewError) as caught:
            build_review_data(folder)
        self.assertIsInstance(caught.exception.code, str)
        self.assertTrue(caught.exception.code)
        self.assertIsInstance(caught.exception.message, str)
        self.assertTrue(caught.exception.message)
        return caught.exception

    def cli(self, *arguments):
        return subprocess.run([sys.executable, "-B", str(SCRIPT), *map(str, arguments)],
                              capture_output=True, timeout=30, check=False)

    def panels(self, model):
        return {item["id"]: item for item in model["panels"]}

    def items(self, model):
        return {item["key"]: item for item in model["items"]}

    def parse(self, document):
        parser = ReviewHTMLParser()
        parser.feed(document)
        parser.close()
        return parser

    def test_production_export_can_be_reviewed_without_source_images(self):
        folder = REPOSITORY / "artifacts/promo/assets/export"
        before = snapshot(folder)
        model = build_review_data(folder)
        self.assertEqual(model["version"], "1.0")
        self.assertEqual(model["mode"], "single")
        self.assertEqual(len(model["items"]), 5)
        self.assertEqual(sum(item["protected"] for item in model["items"]), 2)
        self.assertTrue(model["overview"]["src"].startswith("data:image/png;base64,"))
        self.assertIsNone(self.panels(model)["role:source"]["src"])
        self.assertTrue(self.panels(model)["role:source"]["unavailableReason"])
        self.assertEqual(snapshot(folder), before)

    def test_all_modes_preserve_ids_intent_geometry_and_context(self):
        for mode in ("single", "beforeAfter", "variants"):
            with self.subTest(mode=mode):
                folder, manifest, payload = self.bundle(mode)
                add_context(manifest, payload)
                first = payload["annotations"][0]
                first.update(before="Current wording", after="Target wording",
                             numericDelta=dict(property="margin-top", beforeValue=8, afterValue=24, unit="px"))
                write_documents(folder, manifest, payload)
                self.assertTrue(validate_export(folder)["valid"])
                before = snapshot(folder)
                model = build_review_data(folder)
                items = self.items(model)
                self.assertEqual(model["mode"], mode)
                self.assertEqual(model["screenName"], payload["screenName"])
                self.assertEqual(model["goal"], payload["goal"])
                self.assertEqual(model["codeHints"], [])
                self.assertEqual(model["instructions"], (folder / "instructions.md").read_text())
                self.assertEqual(len(items), 5)  # Three annotations, one correspondence, one directive.
                for annotation in payload["annotations"]:
                    item = items["annotation:" + annotation["id"]]
                    self.assertEqual(item["id"], annotation["id"])
                    self.assertEqual(item["kind"], "annotation")
                    self.assertEqual(item["data"], annotation)
                    self.assertEqual(item["instruction"], annotation["instruction"])
                    self.assertEqual(item["priority"], annotation["priority"])
                    self.assertEqual(item["protected"], annotation.get("doNotChange", False))
                self.assertEqual(items["correspondence:C1"]["data"], payload["correspondences"][0])
                self.assertEqual(items["directive:D1"]["data"], payload["directives"][0])
                self.assertEqual(model["relations"], payload["relations"])
                self.assertEqual(model["excludedAnnotations"], payload["excludedAnnotations"])
                self.assertEqual(model["sourceOfTruth"], manifest["sourceOfTruth"])
                self.assertEqual(snapshot(folder), before)

    def test_visible_text_is_shown_one_line_per_item(self):
        folder, manifest, payload = self.bundle()
        payload["annotations"][0]["visibleText"] = ["Sign in", "ログイン"]
        write_documents(folder, manifest, payload)
        item = self.items(build_review_data(folder))["annotation:A1"]
        self.assertIn(dict(label="画面上の文字", value="Sign in\nログイン"), item["fields"])
        self.assertEqual(item["data"]["visibleText"], ["Sign in", "ログイン"])

    def test_screen_code_hints_are_passed_to_the_review_model(self):
        folder, manifest, payload = self.bundle()
        payload["codeHints"] = [dict(kind="route", value="/login")]
        write_documents(folder, manifest, payload)
        self.assertEqual(build_review_data(folder)["codeHints"], [dict(kind="route", value="/login")])

    def test_code_hints_are_shown_one_hint_per_line_with_their_kind(self):
        folder, manifest, payload = self.bundle()
        hints = [dict(kind="file", value="src/Login.tsx:42"), dict(kind="selector", value=".btn-primary")]
        payload["annotations"][0]["codeHints"] = hints
        write_documents(folder, manifest, payload)
        item = self.items(build_review_data(folder))["annotation:A1"]
        self.assertIn(dict(label="コード上の手がかり", value="file: src/Login.tsx:42\nselector: .btn-primary"),
                      item["fields"])
        self.assertEqual(item["data"]["codeHints"], hints)

    def test_single_overlay_uses_source_dimensions_and_never_overview(self):
        folder, _, payload = self.bundle()
        model = build_review_data(folder)
        panel = self.panels(model)["role:source"]
        self.assertEqual((panel["width"], panel["height"]), (64, 48))
        self.assertEqual((model["overview"]["width"], model["overview"]["height"]), (96, 72))
        self.assertEqual(base64.b64decode(panel["src"].split(",", 1)[1]),
                         (folder / "source-images/source.png").read_bytes())
        targets = self.items(model)["annotation:A1"]["targets"]
        self.assertEqual([(t["panelId"], t["rect"]) for t in targets],
                         [("role:source", payload["annotations"][0]["rect"])])

    def test_constraint_type_does_not_invent_a_protection_flag(self):
        folder, manifest, payload = self.bundle()
        payload["annotations"][0].update(type="constraint", doNotChange=False,
                                         instruction="Increase padding to 24px.")
        write_documents(folder, manifest, payload)
        model = build_review_data(folder)
        item = self.items(model)["annotation:A1"]
        self.assertFalse(item["protected"])
        self.assertEqual(item["data"]["doNotChange"], False)
        self.assertEqual(item["instruction"], "Increase padding to 24px.")
        self.assertTrue(any(warning["code"] == "constraint_flag_mismatch" for warning in model["warnings"]))

    def test_before_after_roles_and_different_image_dimensions_remain_separate(self):
        folder, _, payload = self.bundle("beforeAfter")
        model = build_review_data(folder)
        panels = self.panels(model)
        self.assertEqual((panels["role:before"]["width"], panels["role:before"]["height"]), (64, 48))
        self.assertEqual((panels["role:after"]["width"], panels["role:after"]["height"]), (80, 60))
        targets = {t["panelId"]: t["rect"] for t in self.items(model)["annotation:A1"]["targets"]}
        self.assertEqual(targets, {"role:before": payload["annotations"][0]["beforeRect"],
                                   "role:after": payload["annotations"][0]["afterRect"]})

    def test_variants_use_keys_not_duplicate_display_labels(self):
        folder, manifest, payload = self.bundle("variants")
        for variant in payload["variants"]:
            variant["label"] = "Same label"
        write_documents(folder, manifest, payload)
        model = build_review_data(folder)
        panels = self.panels(model)
        self.assertEqual(set(panels), {"variant:web", "variant:app"})
        self.assertEqual((panels["variant:web"]["width"], panels["variant:app"]["width"]), (64, 32))
        self.assertTrue(all(p["src"] for p in panels.values()))
        item = self.items(model)["annotation:A1"]
        self.assertEqual(set(item["panelIds"]), {"variant:web", "variant:app"})
        self.assertEqual(item["data"]["variantInstructions"], payload["annotations"][0]["variantInstructions"])

    def test_missing_source_images_are_explicit_fallbacks_in_all_modes(self):
        for mode in ("single", "beforeAfter", "variants"):
            with self.subTest(mode=mode):
                folder, _, _ = self.bundle(mode, sources=False)
                model = build_review_data(folder)
                self.assertTrue(model["overview"]["src"])
                self.assertTrue(model["panels"])
                for panel in model["panels"]:
                    self.assertIsNone(panel["src"])
                    self.assertTrue(panel["unavailableReason"])

    def test_declared_source_directory_with_missing_known_image_does_not_guess(self):
        folder, _, _ = self.bundle()
        image = folder / "source-images/source.png"
        image.rename(image.with_name("a-different-picture.png"))
        model = build_review_data(folder)
        self.assertIsNone(self.panels(model)["role:source"]["src"])
        self.assertTrue(model["warnings"])

    def test_undeclared_source_directory_is_not_opened(self):
        folder, _, _ = self.bundle(sources=False)
        directory = folder / "source-images"
        directory.mkdir()
        os.mkfifo(directory / "source.png")
        model = build_review_data(folder)
        self.assertIsNone(self.panels(model)["role:source"]["src"])

    def test_dimension_mismatch_falls_back_without_changing_geometry(self):
        for mode, filename, panel_id in (("single", "source.png", "role:source"),
                                         ("variants", "variant-web.png", "variant:web")):
            with self.subTest(mode=mode):
                folder, _, payload = self.bundle(mode)
                (folder / "source-images" / filename).write_bytes(static_png(8, 9))
                model = build_review_data(folder)
                panel = self.panels(model)[panel_id]
                self.assertIsNone(panel["src"])
                self.assertTrue(panel["unavailableReason"])
                self.assertEqual(self.items(model)["annotation:A1"]["data"], payload["annotations"][0])

    def test_exif_source_images_fall_back_without_changing_other_panels_or_instructions(self):
        from test_png_validation import chunk

        # Little-endian TIFF with EXIF orientation 6 (90 degrees). The generator
        # deliberately does not interpret it or depend on browser orientation rules.
        exif = bytes.fromhex("49492a0008000000010012010300010000000600000000000000")
        for mode, filename, panel_id in (("single", "source.png", "role:source"),
                                         ("beforeAfter", "before.png", "role:before"),
                                         ("variants", "variant-web.png", "variant:web")):
            with self.subTest(mode=mode):
                folder, manifest, payload = self.bundle(mode)
                add_context(manifest, payload)
                write_documents(folder, manifest, payload)
                baseline = build_review_data(folder)
                source = folder / "source-images" / filename
                original = source.read_bytes()
                # A text chunk mentioning eXIf is not EXIF: scan chunk boundaries,
                # not arbitrary byte substrings in image data or other metadata.
                source.write_bytes(original[:33] + chunk(b"tEXt", b"Description\0eXIf") + original[33:])
                self.assertTrue(self.panels(build_review_data(folder))[panel_id]["src"])
                source.write_bytes(original[:33] + chunk(b"eXIf", exif) + original[33:])
                overview_path = folder / "annotated.png"
                overview = overview_path.read_bytes()
                overview = overview[:33] + chunk(b"eXIf", exif) + overview[33:]
                overview_path.write_bytes(overview)
                before = snapshot(folder)

                model = build_review_data(folder)
                panels = self.panels(model)
                self.assertIsNone(panels[panel_id]["src"])
                self.assertIn("EXIF", panels[panel_id]["unavailableReason"])
                self.assertIsNone(panels[panel_id]["filename"])
                warnings = [warning for warning in model["warnings"]
                            if warning["code"] == "source_orientation_unverified"]
                self.assertEqual([warning["path"] for warning in warnings], [panel_id])
                for other_id, panel in self.panels(baseline).items():
                    if other_id != panel_id:
                        self.assertEqual(panels[other_id], panel)
                self.assertEqual(base64.b64decode(model["overview"]["src"].split(",", 1)[1]), overview)
                for key in ("items", "instructions", "relations", "excludedAnnotations", "sourceOfTruth"):
                    self.assertEqual(model[key], baseline[key])
                self.assertNotEqual(model["bundleFingerprint"], baseline["bundleFingerprint"])
                self.assertEqual(snapshot(folder), before)

    def test_ambiguous_or_unsafe_variant_keys_disable_all_variant_overlays(self):
        for keys in (("web", "WEB"), ("web/desktop", "app"), ("日本語", "app"), ("a.b", "a-b")):
            with self.subTest(keys=keys):
                folder, manifest, payload = self.bundle("variants")
                mapping = dict(zip(("web", "app"), keys))
                for variant in payload["variants"]:
                    variant["key"] = mapping[variant["key"]]
                for annotation in payload["annotations"]:
                    for field in ("variantRects", "variantInstructions"):
                        for entry in annotation[field]:
                            entry["variantKey"] = mapping[entry["variantKey"]]
                write_documents(folder, manifest, payload)
                model = build_review_data(folder)
                self.assertTrue(all(p["src"] is None and p["unavailableReason"] for p in model["panels"]))
                self.assertTrue(model["warnings"])

    def test_legacy_variant_metadata_keeps_textual_review_without_guessed_mapping(self):
        folder, manifest, payload = self.bundle("variants")
        del payload["variants"]
        write_documents(folder, manifest, payload)
        model = build_review_data(folder)
        self.assertEqual(len(model["items"]), 3)
        self.assertTrue(all(p["src"] is None for p in model["panels"]))
        self.assertTrue(model["warnings"])

    def test_coordinate_edge_cases_are_preserved_instead_of_silently_clamped(self):
        cases = [dict(x=-4, y=2, width=20, height=12), dict(x=2, y=3, width=0, height=9),
                 dict(x=9999, y=9999, width=2, height=3)]
        for rect in cases:
            with self.subTest(rect=rect):
                folder, manifest, payload = self.bundle()
                manifest["annotations"][0]["rect"] = deepcopy(rect)
                payload["annotations"][0]["rect"] = deepcopy(rect)
                write_documents(folder, manifest, payload)
                model = build_review_data(folder)
                self.assertEqual(self.items(model)["annotation:A1"]["data"]["rect"], rect)

    def test_invalid_bundle_contracts_fail_before_output(self):
        mutations = [lambda m, p: m.update(mode="beforeAfter"),
                     lambda m, p: p["annotations"][0].update(id="A99"),
                     lambda m, p: p["annotations"][0]["rect"].update(x=5),
                     lambda m, p: m["files"].append(dict(name="../outside.png", role="source"))]
        for mutate in mutations:
            with self.subTest(mutation=mutate):
                folder, manifest, payload = self.bundle()
                mutate(manifest, payload)
                write_documents(folder, manifest, payload)
                before = snapshot(folder)
                self.reject(folder)
                self.assertEqual(snapshot(folder), before)

    def test_duplicate_invalid_or_future_json_is_rejected(self):
        invalid = ['{"schemaVersion":"1.5.0","schemaVersion":"1.5.0"}',
                   '{"value":NaN}', '{not JSON', '[1,2]', '{"schemaVersion":"9.0.0"}']
        for content in invalid:
            with self.subTest(content=content):
                folder, _, _ = self.bundle()
                (folder / "annotations.json").write_text(content)
                self.reject(folder)

    def test_json_walk_rejects_unsafe_numbers_surrogates_and_deep_nesting(self):
        for extra, code in (('9007199254740992', "unsafe_number"), ('-1e16', "unsafe_number"),
                            ('"x\\udc00"', "invalid_json"), ('1e999', "invalid_json"),
                            ("[" * 70 + "]" * 70, "resource_limit")):
            with self.subTest(extra=extra[:16]):
                folder, _, payload = self.bundle()
                text = json.dumps(payload)
                (folder / "annotations.json").write_text(text[:-1] + ', "extra": ' + extra + "}")
                error = self.reject(folder)
                self.assertEqual(error.code, "invalid_export")
                self.assertIn(code + ": annotations.json", error.message)
        for extra in ('9007199254740991', '"\\ud83d\\ude00 and \\\\ud800"'):
            with self.subTest(extra=extra):
                folder, _, payload = self.bundle()
                text = json.dumps(payload)
                (folder / "annotations.json").write_text(text[:-1] + ', "extra": ' + extra + "}")
                build_review_data(folder)

    def test_corrupt_overview_and_known_source_png_fail_and_do_not_modify_inputs(self):
        for name in ("annotated.png", "source-images/source.png"):
            with self.subTest(name=name):
                folder, _, _ = self.bundle()
                path = folder / name
                damaged = bytearray(path.read_bytes())
                damaged[-5] ^= 1
                path.write_bytes(damaged)
                before = snapshot(folder)
                self.reject(folder)
                self.assertEqual(snapshot(folder), before)

    def test_external_symlinks_and_special_files_are_rejected_without_hanging(self):
        for name in ("instructions.md", "annotated.png", "source-images/source.png"):
            for kind in ("symlink", "fifo"):
                with self.subTest(name=name, kind=kind):
                    folder, _, _ = self.bundle()
                    path = folder / name
                    original = path.read_bytes()
                    outside = self.root / f"external-{self.serial}"
                    outside.write_bytes(original)
                    path.unlink()
                    if kind == "symlink":
                        path.symlink_to(outside)
                    else:
                        os.mkfifo(path)
                    result = self.cli(folder, "--output", self.root / f"out-{self.serial}.html", "--json")
                    self.assertEqual(result.returncode, 1, result.stderr)
                    self.assertIn("error", json.loads(result.stdout))
                    self.assertEqual(outside.read_bytes(), original)

    def test_even_internal_links_are_not_used_as_embedded_input(self):
        for name in ("annotations.json", "instructions.md", "source-images/source.png"):
            with self.subTest(name=name):
                folder, _, _ = self.bundle()
                path = folder / name
                target = path.with_name("internal-copy" + path.suffix)
                path.rename(target)
                path.symlink_to(target.name)
                before = snapshot(folder)
                self.reject(folder)
                self.assertEqual(snapshot(folder), before)

    def test_limits_bound_items_panels_text_and_image_processing(self):
        for constant, limit, mode in (("MAX_REVIEW_ITEMS", 2, "single"),
                                      ("MAX_PANELS", 1, "variants"),
                                      ("MAX_TEXT_BYTES", 8, "single"),
                                      ("MAX_IMAGE_BYTES", 8, "single"),
                                      ("MAX_IMAGE_TOTAL_BYTES", 8, "single"),
                                      ("MAX_IMAGE_DECODED_BYTES", 8, "single"),
                                      ("MAX_TOTAL_DECODED_BYTES", 8, "single")):
            with self.subTest(constant=constant):
                folder, _, _ = self.bundle(mode)
                before = snapshot(folder)
                with patch.object(review_export, constant, limit):
                    self.reject(folder)
                self.assertEqual(snapshot(folder), before)
                self.assertTrue(build_review_data(folder)["items"], "A limit failure must not poison a later retry")

    def test_total_image_budgets_are_cumulative_and_accept_the_exact_boundary(self):
        folder, _, _ = self.bundle()
        total_bytes = sum((folder / name).stat().st_size
                          for name in ("annotated.png", "source-images/source.png"))
        total_decoded = (96 * 4 + 1) * 72 + (64 * 4 + 1) * 48
        for constant, boundary in (("MAX_IMAGE_TOTAL_BYTES", total_bytes),
                                   ("MAX_TOTAL_DECODED_BYTES", total_decoded)):
            with self.subTest(constant=constant):
                with patch.object(review_export, constant, boundary):
                    self.assertTrue(self.panels(build_review_data(folder))["role:source"]["src"])
                with patch.object(review_export, constant, boundary - 1):
                    self.reject(folder)

    def test_one_bit_png_is_charged_for_its_browser_raster_not_only_small_scanlines(self):
        from test_png_validation import ihdr, png

        folder, _, _ = self.bundle(sources=False)
        # 16x8, one-bit gray: 24 decoded scanline bytes, but at least 512 RGBA bytes.
        (folder / "annotated.png").write_bytes(png(bytes(3 * 8), header=ihdr(16, 8, depth=1, color=0)))
        with patch.object(review_export, "MAX_IMAGE_DECODED_BYTES", 511):
            self.assertEqual(self.reject(folder).code, "resource_limit")
        with patch.object(review_export, "MAX_IMAGE_DECODED_BYTES", 512):
            self.assertEqual(build_review_data(folder)["overview"]["width"], 16)

    def test_total_png_budget_includes_all_browser_rasters_for_low_bit_depth_images(self):
        from test_png_validation import ihdr, png

        folder, _, _ = self.bundle()
        for name, width, height in (("annotated.png", 96, 72), ("source-images/source.png", 64, 48)):
            raw = bytes((1 + (width + 7) // 8) * height)
            (folder / name).write_bytes(png(raw, header=ihdr(width, height, depth=1, color=0)))
        # Both images separately fit; their combined browser rasters are the limit.
        total = (96 * 72 + 64 * 48) * 4
        with patch.object(review_export, "MAX_IMAGE_DECODED_BYTES", 96 * 72 * 4):
            with patch.object(review_export, "MAX_TOTAL_DECODED_BYTES", total - 1):
                self.assertEqual(self.reject(folder).code, "resource_limit")
            with patch.object(review_export, "MAX_TOTAL_DECODED_BYTES", total):
                self.assertTrue(self.panels(build_review_data(folder))["role:source"]["src"])

    def test_item_key_limit_counts_utf8_bytes_including_kind_prefix(self):
        # 245 bytes of ID + 11 bytes of "annotation:" = the public 256-byte limit.
        identifiers = ["A" * 245, "A" + "あ" * 81 + "B", "😀" * 61 + "A"]
        for identifier in identifiers:
            with self.subTest(identifier=identifier[:10]):
                folder, manifest, payload = self.bundle()
                self.assertEqual(len(("annotation:" + identifier).encode("utf-8")), 256)
                for data in (manifest, payload):
                    data["annotations"][0]["id"] = identifier
                write_documents(folder, manifest, payload)
                self.assertIn("annotation:" + identifier, self.items(build_review_data(folder)))
                for data in (manifest, payload):
                    data["annotations"][0]["id"] = identifier + "X"
                write_documents(folder, manifest, payload)
                self.assertEqual(self.reject(folder).code, "resource_limit")

    def test_numeric_values_at_javascript_safe_integer_boundary_are_preserved(self):
        boundary = 2 ** 53 - 1
        for value in (boundary, -boundary, float(boundary), float(-boundary)):
            with self.subTest(value=value):
                folder, manifest, payload = self.bundle()
                payload["annotations"][0]["numericDelta"] = dict(
                    property="measurement", beforeValue=value, afterValue=1, unit="px")
                write_documents(folder, manifest, payload)
                model = build_review_data(folder)
                self.assertEqual(self.items(model)["annotation:A1"]["data"]["numericDelta"]["beforeValue"], value)

    def test_unsafe_integer_values_including_integral_floats_are_rejected(self):
        for value in (2 ** 53, -(2 ** 53), 2 ** 53 + 1, float(2 ** 53), -float(2 ** 53), 1e100):
            with self.subTest(value=value):
                folder, manifest, payload = self.bundle()
                payload["annotations"][0]["numericDelta"] = dict(
                    property="measurement", beforeValue=value, afterValue=1, unit="px")
                write_documents(folder, manifest, payload)
                # The existing portable validator accepts finite unbounded numeric deltas;
                # the HTML consumer must refuse values JavaScript would silently round.
                self.assertTrue(validate_export(folder)["valid"])
                error = self.reject(folder)
                self.assertTrue(error.code == "unsafe_number" or "unsafe_number" in error.message)

    def test_fingerprint_is_location_independent_and_deterministic(self):
        folder, _, _ = self.bundle("variants")
        original = build_review_data(folder)
        moved = self.root / "moved 日本語"
        shutil.copytree(folder, moved)
        copied = build_review_data(moved)
        self.assertRegex(original["bundleFingerprint"], r"^sha256:[0-9a-f]{64}$")
        self.assertEqual(original["bundleFingerprint"], copied["bundleFingerprint"])
        self.assertEqual(original, build_review_data(folder))

    def test_fingerprint_changes_when_same_ids_refer_to_changed_contract_or_images(self):
        for name in ("annotations.json", "instructions.md", "annotated.png", "source-images/source.png"):
            with self.subTest(name=name):
                folder, manifest, payload = self.bundle()
                original = build_review_data(folder)["bundleFingerprint"]
                if name == "annotations.json":
                    payload["annotations"][0]["instruction"] += " A new instruction."
                    write_documents(folder, manifest, payload)
                elif name.endswith(".png"):
                    # Add a valid ancillary tEXt chunk without changing mapped dimensions.
                    from test_png_validation import chunk
                    path = folder / name
                    data = path.read_bytes()
                    path.write_bytes(data[:-12] + chunk(b"tEXt", b"Comment\x00Changed bytes") + data[-12:])
                else:
                    (folder / name).write_text("Changed intent, same annotation IDs.\n")
                self.assertNotEqual(original, build_review_data(folder)["bundleFingerprint"])

    def test_same_id_names_in_different_kinds_remain_distinct_review_keys(self):
        folder, manifest, payload = self.bundle()
        add_context(manifest, payload)
        payload["directives"][0]["id"] = "A1"
        payload["correspondences"][0]["id"] = "A1"
        write_documents(folder, manifest, payload)
        keys = set(self.items(build_review_data(folder)))
        self.assertTrue({"annotation:A1", "directive:A1", "correspondence:A1"}.issubset(keys))

    def test_html_embedding_preserves_hostile_text_as_data(self):
        folder, manifest, payload = self.bundle()
        value = '</script><script>globalThis.injected=1</script><img src="https://invalid.example/x" onerror="alert(1)"> & 日本語\u2028\u2029'
        payload["screenName"] = value
        payload["goal"] = value
        payload["annotations"][0]["instruction"] = value
        write_documents(folder, manifest, payload)
        (folder / "instructions.md").write_text(value)
        model = build_review_data(folder)
        document = render_html(model)
        parser = self.parse(document)
        self.assertEqual(parser.model(), model)
        self.assertNotIn('<script>globalThis.injected=1</script>', document)
        self.assertNotIn('onerror="alert(1)"', document)
        self.assertFalse(any(name.lower().startswith("on") for _, attrs in parser.attributes for name in attrs))

    def test_generated_html_is_self_contained_with_restrictive_script_and_network_policy(self):
        folder, _, _ = self.bundle("variants")
        document = render_html(build_review_data(folder))
        parser = self.parse(document)
        self.assertTrue(document.lstrip().lower().startswith("<!doctype html"))
        self.assertNotRegex(document, r"@@[A-Z_]+@@")
        self.assertIsNotNone(parser.policy)
        self.assertIn("connect-src 'none'", parser.policy)
        self.assertIn("default-src 'none'", parser.policy)
        script_policy = next((p for p in parser.policy.split(";") if p.strip().startswith("script-src ")), "")
        self.assertNotIn("'unsafe-eval'", script_policy)
        self.assertNotIn("'unsafe-inline'", script_policy)
        for tag, attrs in parser.attributes:
            if "src" in attrs:
                self.assertTrue(attrs["src"].startswith("data:image/png;base64,"), (tag, attrs["src"]))
            if tag == "link":
                self.fail("A standalone review must not load an external stylesheet/font")
        for script in parser.scripts:
            self.assertNotIn("src", script["attrs"])
            if script["attrs"].get("type") == "application/json":
                continue
            digest = base64.b64encode(hashlib.sha256(script["text"].encode()).digest()).decode()
            nonce = script["attrs"].get("nonce")
            self.assertTrue(("'sha256-" + digest + "'") in script_policy
                            or (nonce is not None and ("'nonce-" + nonce + "'") in script_policy),
                            "Every executable inline script must be authorized by its content hash or nonce")

    def test_write_review_creates_a_portable_document_without_touching_the_bundle(self):
        folder, _, _ = self.bundle()
        before = snapshot(folder)
        output = self.root / "review 日本語.html"
        model = write_review(folder, output)
        self.assertEqual(self.parse(output.read_text()).model(), model)
        self.assertEqual(snapshot(folder), before)
        moved = self.root / "another-place.html"
        output.rename(moved)
        self.assertEqual(self.parse(moved.read_text()).model()["bundleFingerprint"], model["bundleFingerprint"])

    def test_write_review_never_overwrites_existing_file_or_symlink(self):
        folder, _, _ = self.bundle()
        sentinel = self.root / "sentinel.html"
        sentinel.write_bytes(b"Existing output must survive")
        link = self.root / "link.html"
        link.symlink_to(sentinel)
        dangling = self.root / "dangling.html"
        dangling.symlink_to(self.root / "missing.html")
        for output in (sentinel, link, dangling):
            with self.subTest(output=output.name):
                before = snapshot(self.root)
                with self.assertRaises(ReviewError):
                    write_review(folder, output)
                self.assertEqual(snapshot(self.root), before)
        self.assertEqual(sentinel.read_bytes(), b"Existing output must survive")

    def test_write_review_rejects_output_inside_input_or_wrong_extension(self):
        folder, _, _ = self.bundle()
        for output in (folder / "review.html", folder / "source-images/review.html", self.root / "review.txt"):
            with self.subTest(output=output):
                before = snapshot(self.root)
                with self.assertRaises(ReviewError):
                    write_review(folder, output)
                self.assertEqual(snapshot(self.root), before)

    def test_output_parent_link_cannot_redirect_a_write_into_the_bundle(self):
        folder, _, _ = self.bundle()
        alias = self.root / "bundle-alias"
        alias.symlink_to(folder, target_is_directory=True)
        before = snapshot(folder)
        with self.assertRaises(ReviewError):
            write_review(folder, alias / "review.html")
        self.assertEqual(snapshot(folder), before)

    def test_output_created_during_generation_is_never_overwritten(self):
        folder, _, _ = self.bundle()
        output = self.root / "review.html"
        original_link = os.link

        def racing_link(*arguments, **options):
            output.write_bytes(b"Another process created this output")
            return original_link(*arguments, **options)

        with patch.object(review_export.os, "link", side_effect=racing_link):
            with self.assertRaises(ReviewError):
                write_review(folder, output)
        self.assertEqual(output.read_bytes(), b"Another process created this output")
        self.assertFalse(list(self.root.glob(".patchlens-review-*.tmp")))

    def test_output_ancestor_swap_during_render_cannot_write_into_the_input_bundle(self):
        folder, _, _ = self.bundle()
        (folder / "leaf").mkdir()
        parent = self.root / "selected-parent"
        (parent / "leaf").mkdir(parents=True)
        moved_parent = self.root / "original-parent"
        output = parent / "leaf/review.html"
        before = snapshot(folder)
        original_render = render_html

        def swap_ancestor(model):
            document = original_render(model)
            parent.rename(moved_parent)
            parent.symlink_to(folder, target_is_directory=True)
            return document

        with patch.object(review_export, "render_html", side_effect=swap_ancestor):
            try:
                model = write_review(folder, output)
            except ReviewError:
                # Rejecting a changed destination is also safe; partial input writes are not.
                pass
            else:
                pinned_output = moved_parent / "leaf/review.html"
                self.assertTrue(pinned_output.is_file())
                self.assertEqual(self.parse(pinned_output.read_text()).model(), model)
        self.assertEqual(snapshot(folder), before)
        self.assertFalse((folder / "leaf/review.html").exists())

    def test_write_failure_cleans_temporary_file_and_allows_retry(self):
        folder, _, _ = self.bundle()
        output = self.root / "review.html"
        before = snapshot(self.root)
        with patch.object(review_export.os, "fsync", side_effect=OSError("synthetic full disk")):
            with self.assertRaises(ReviewError):
                write_review(folder, output)
        self.assertEqual(snapshot(self.root), before)
        model = write_review(folder, output)
        self.assertEqual(self.parse(output.read_text()).model(), model)

    def test_invalid_input_does_not_leave_partial_output_and_can_be_retried(self):
        folder, _, _ = self.bundle()
        original = (folder / "annotated.png").read_bytes()
        (folder / "annotated.png").write_bytes(b"broken PNG")
        output = self.root / "review.html"
        before = snapshot(self.root)
        with self.assertRaises(ReviewError):
            write_review(folder, output)
        self.assertEqual(snapshot(self.root), before)
        (folder / "annotated.png").write_bytes(original)
        model = write_review(folder, output)
        self.assertTrue(output.is_file())
        self.assertEqual(self.parse(output.read_text()).model()["bundleFingerprint"], model["bundleFingerprint"])

    def test_cli_json_success_and_error_contracts(self):
        folder, _, _ = self.bundle("variants")
        output = self.root / "review.html"
        result = self.cli(folder, "--output", output, "--json")
        self.assertEqual((result.returncode, result.stderr), (0, b""))
        report = json.loads(result.stdout)
        self.assertEqual(report["reviewVersion"], "1.0")
        self.assertEqual(report["counts"], dict(items=3, panels=2, embeddedPanels=2))
        self.assertEqual(report["bundleFingerprint"], self.parse(output.read_text()).model()["bundleFingerprint"])
        self.assertIsInstance(report["warnings"], list)
        retry = self.cli(folder, "--output", output, "--json")
        self.assertEqual(retry.returncode, 1)
        error = json.loads(retry.stdout)["error"]
        self.assertTrue(error["code"])
        self.assertTrue(error["message"])
        self.assertNotIn("Traceback", retry.stderr.decode())

    def test_cli_argument_errors_are_distinct_and_do_not_emit_control_sequences(self):
        folder, _, _ = self.bundle()
        for arguments in ([], [folder], [folder, "--unknown\x1b[2J"], [folder, "--output"]):
            with self.subTest(arguments=arguments):
                result = self.cli(*arguments)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(result.stdout, b"")
                self.assertNotIn(b"\x1b", result.stderr)

    def test_cli_interrupt_is_not_reported_as_a_finished_review(self):
        folder, _, _ = self.bundle()
        output = self.root / "review.html"
        stdout, stderr = io.StringIO(), io.StringIO()
        with patch.object(review_export, "write_review", side_effect=KeyboardInterrupt), \
                redirect_stdout(stdout), redirect_stderr(stderr):
            code = main([str(folder), "--output", str(output), "--json"])
        self.assertEqual(code, 130)
        self.assertEqual(stdout.getvalue(), "")
        self.assertTrue(stderr.getvalue())
        self.assertFalse(output.exists())


if __name__ == "__main__":
    unittest.main()
