"""check_schemas.py の JSON Schema 検証・書式・3 者同期チェックの正例・負例テスト。"""

import json
from pathlib import Path
import shutil
import tempfile
import unittest

from check_schemas import (
    SchemaValidator,
    check,
    check_camel_case_keys,
    check_json_indentation,
    check_three_way_sync,
)

REPO_ROOT = Path(__file__).resolve().parent.parent


class SchemaCheckTests(unittest.TestCase):
    def copy_minimal_sync_tree(self):
        temp = tempfile.TemporaryDirectory(prefix="patchlens-schema-sync-")
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        for rel in (
            "docs/schemas",
            "PatchLens/Models",
            "PatchLens/Services/AgentReportCheck.swift",
            "scripts/instruction_validation.py",
            "scripts/validate_export.py",
        ):
            src = REPO_ROOT / rel
            dst = root / rel
            if src.is_dir():
                shutil.copytree(src, dst)
            else:
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(src, dst)
        return root

    def test_validator_catches_unknown_property_and_constraints(self):
        validator = SchemaValidator(REPO_ROOT / "docs/schemas")
        valid_session = json.loads((REPO_ROOT / "docs/examples/review_session.json").read_text(encoding="utf-8"))
        schema = REPO_ROOT / "docs/schemas/review_session.schema.json"
        self.assertEqual(validator.validate(valid_session, schema), [])

        with_unknown = dict(valid_session, extraUnknownField="oops")
        errors = validator.validate(with_unknown, schema)
        self.assertTrue(any("additional property 'extraUnknownField'" in e for e in errors), errors)

        bad_enum = json.loads(json.dumps(valid_session))
        bad_enum["items"][0]["status"] = "invalidStatus"
        errors_enum = validator.validate(bad_enum, schema)
        self.assertTrue(any("not in enum" in e for e in errors_enum), errors_enum)

    def test_validator_supports_any_of_one_of_and_numeric_bounds(self):
        with tempfile.TemporaryDirectory() as directory:
            schema_path = Path(directory) / "test.schema.json"
            schema_path.write_text(
                json.dumps(
                    {
                        "type": "object",
                        "required": ["val", "choice", "exact"],
                        "properties": {
                            "val": {"type": "number", "exclusiveMinimum": 0, "maximum": 10},
                            "choice": {"anyOf": [{"type": "string", "minLength": 2}, {"type": "integer"}]},
                            "exact": {"oneOf": [{"type": "integer", "minimum": 5}, {"type": "integer", "maximum": 2}]},
                        },
                    }
                ),
                encoding="utf-8",
            )
            validator = SchemaValidator(directory)
            self.assertEqual(validator.validate({"val": 1, "choice": "ok", "exact": 6}, schema_path), [])
            self.assertTrue(validator.validate({"val": 0, "choice": "ok", "exact": 6}, schema_path))
            self.assertTrue(validator.validate({"val": 1, "choice": "a", "exact": 6}, schema_path))
            self.assertTrue(validator.validate({"val": 1, "choice": "ok", "exact": 3}, schema_path))

    def test_wrong_indentation_is_rejected(self):
        good = json.dumps({"a": {"b": 1}}, indent=2)
        self.assertEqual(check_json_indentation(good, "good.json"), [])

        four_space = json.dumps({"a": {"b": 1}}, indent=4)
        errors = check_json_indentation(four_space, "four.json")
        self.assertTrue(any("4-space indent (expected 2)" in e for e in errors), errors)

        tabbed = '{\n\t"a": 1\n}\n'
        tab_errors = check_json_indentation(tabbed, "tab.json")
        self.assertTrue(any("tab indentation" in e for e in tab_errors), tab_errors)

    def test_snake_case_key_is_rejected_while_exempt_maps_pass(self):
        self.assertEqual(
            check_camel_case_keys(
                {"$schema": "x", "glossary": {"actionVerb": {"ADD": "add"}}, "targetRect": {"x": 1}},
                "ok.json",
            ),
            [],
        )
        errors = check_camel_case_keys({"target_rect": {"x": 1}}, "bad.json")
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("target_rect", errors[0])

    def test_swift_schema_enum_mismatch_is_rejected(self):
        root = self.copy_minimal_sync_tree()
        self.assertEqual(check_three_way_sync(root), [])

        ann_swift = root / "PatchLens/Models/Annotation.swift"
        ann_swift.write_text(
            ann_swift.read_text(encoding="utf-8").replace("    case note\n", "    case note\n    case drifted\n"),
            encoding="utf-8",
        )
        problems = check_three_way_sync(root)
        self.assertTrue(any("AnnotationType" in p and "annotation.schema.json" in p for p in problems), problems)
        self.assertTrue(any("SUPPORTED_ANNOTATION_TYPES" in p for p in problems), problems)

    def test_swift_python_version_and_mode_mismatch_is_rejected(self):
        root = self.copy_minimal_sync_tree()
        doc_swift = root / "PatchLens/Models/ProjectDocument.swift"
        doc_swift.write_text(
            doc_swift.read_text(encoding="utf-8").replace(
                'static let currentSchemaVersion = "1.5.0"',
                'static let currentSchemaVersion = "1.6.0"',
            ),
            encoding="utf-8",
        )
        problems = check_three_way_sync(root)
        self.assertTrue(any("currentSchemaVersion" in p and "validate_export.py" in p for p in problems), problems)

        root2 = self.copy_minimal_sync_tree()
        val_export = root2 / "scripts/validate_export.py"
        val_export.write_text(
            val_export.read_text(encoding="utf-8").replace(
                'MODES = ("single", "beforeAfter", "variants")',
                'MODES = ("single", "beforeAfter")',
            ),
            encoding="utf-8",
        )
        problems2 = check_three_way_sync(root2)
        self.assertTrue(any("ProjectMode" in p and "MODES" in p for p in problems2), problems2)

    def test_repository_passes(self):
        self.assertEqual(check(REPO_ROOT), [])


if __name__ == "__main__":
    unittest.main()
