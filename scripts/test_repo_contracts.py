"""合成フィクスチャで check_repo_contracts.py の各検査 (a)-(e) の合格・違反検出を確認する。"""

import json
from pathlib import Path
import plistlib
import tempfile
import unittest

from check_repo_contracts import check

VALID_PROJECT_YML = """\
name: PatchLens
options:
  deploymentTarget:
    macOS: "14.0"
settings:
  base:
    SWIFT_VERSION: "5.0"
targets:
  PatchLens:
    type: application
    settings:
      base:
        ENABLE_HARDENED_RUNTIME: YES
    entitlements:
      path: PatchLens/PatchLens.entitlements
      properties:
        com.apple.security.app-sandbox: true
        com.apple.security.files.user-selected.read-write: true
"""

VALID_ENTITLEMENTS = plistlib.dumps(
    {
        "com.apple.security.app-sandbox": True,
        "com.apple.security.files.user-selected.read-write": True,
    }
)

VALID_GITIGNORE = "\n".join(
    ["*.xcodeproj", "build/", "DerivedData/", ".build/", "__pycache__/", "*.pyc"]
) + "\n"

VALID_SAMPLE_PROJECT = {
    "schemaVersion": "1.5.0",
    "mode": "single",
    "goal": "Clarify CTA spacing.",
    "screenName": "Login",
    "annotations": [
        {
            "id": "A1",
            "type": "spacing",
            "priority": "high",
            "instruction": "Increase spacing to 32px.",
            "doNotChange": False,
            "status": "confirmed",
            "targetRect": {"x": 10, "y": 20, "width": 100, "height": 40},
        },
        {
            "id": "A2",
            "type": "note",
            "priority": "low",
            "instruction": "Draft note.",
            "doNotChange": False,
            "status": "candidate",
            "targetRect": {"x": 0, "y": 0, "width": 10, "height": 10},
        },
    ],
}

VALID_SITE_ANNOTATIONS = {
    "schemaVersion": "1.5.0",
    "mode": "single",
    "goal": "Clarify CTA spacing.",
    "screenName": "Login",
    "annotations": [
        {
            "id": "A1",
            "type": "spacing",
            "priority": "high",
            "instruction": "Increase spacing to 32px.",
            "doNotChange": False,
            "rect": {"x": 10, "y": 20, "width": 100, "height": 40},
        }
    ],
}


class RepoContractsTests(unittest.TestCase):
    def build_fixture(self, overrides=None, tracked_files=None):
        files = {
            "project.yml": VALID_PROJECT_YML,
            "PatchLens/PatchLens.entitlements": VALID_ENTITLEMENTS,
            ".gitignore": VALID_GITIGNORE,
            "samples/FirstContract.patchlens/project.json": json.dumps(VALID_SAMPLE_PROJECT, indent=2),
            "site/first-contract/annotations.json": json.dumps(VALID_SITE_ANNOTATIONS, indent=2),
            "README.md": "See [spec](docs/spec/01.md) and [web](https://example.com) and [anchor](#top).\n",
            "docs/spec/01.md": "Back to [root](../../README.md).\n",
            "samples/README.md": "Sample [guide](../docs/spec/01.md).\n",
        }
        files.update(overrides or {})
        temp = tempfile.TemporaryDirectory(prefix="patchlens-repo-contracts-")
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        for rel, content in files.items():
            path = root / rel
            if content is None:
                continue
            path.parent.mkdir(parents=True, exist_ok=True)
            if isinstance(content, bytes):
                path.write_bytes(content)
            else:
                path.write_text(content, encoding="utf-8")
        default_tracked = sorted(k for k, v in files.items() if v is not None)
        return root, default_tracked if tracked_files is None else tracked_files

    def test_valid_fixture_passes(self):
        root, tracked = self.build_fixture()
        self.assertEqual(check(root, tracked_files=tracked), [])

    def test_a_project_yml_settings_mismatch_is_reported(self):
        cases = [
            ('macOS: "14.0"', 'macOS: "13.0"', "deploymentTarget.macOS"),
            ('SWIFT_VERSION: "5.0"', 'SWIFT_VERSION: "6.0"', "SWIFT_VERSION"),
            ("ENABLE_HARDENED_RUNTIME: YES", "ENABLE_HARDENED_RUNTIME: NO", "ENABLE_HARDENED_RUNTIME"),
        ]
        for before, after, label in cases:
            with self.subTest(label=label):
                root, tracked = self.build_fixture({"project.yml": VALID_PROJECT_YML.replace(before, after)})
                problems = check(root, tracked_files=tracked)
                self.assertTrue(any("contract(a):" in p and label in p for p in problems), problems)

    def test_b_entitlements_drift_and_excess_privilege_are_reported(self):
        extra = plistlib.dumps(
            {
                "com.apple.security.app-sandbox": True,
                "com.apple.security.files.user-selected.read-write": True,
                "com.apple.security.network.client": True,
            }
        )
        root, tracked = self.build_fixture({"PatchLens/PatchLens.entitlements": extra})
        problems = check(root, tracked_files=tracked)
        self.assertTrue(any("contract(b):" in p and "differ" in p for p in problems), problems)

        both_extra_yml = VALID_PROJECT_YML + "        com.apple.security.network.client: true\n"
        root2, tracked2 = self.build_fixture(
            {"project.yml": both_extra_yml, "PatchLens/PatchLens.entitlements": extra}
        )
        problems2 = check(root2, tracked_files=tracked2)
        self.assertTrue(any("contract(b):" in p and "least-privilege" in p for p in problems2), problems2)

    def test_c_missing_gitignore_entry_and_forbidden_tracked_files_are_reported(self):
        root, tracked = self.build_fixture({".gitignore": "*.xcodeproj\nbuild/\n"})
        problems = check(root, tracked_files=tracked)
        self.assertTrue(any("contract(c):" in p and "__pycache__/" in p for p in problems), problems)
        self.assertTrue(any("contract(c):" in p and "*.pyc" in p for p in problems), problems)

        for bad_file in (
            "PatchLens.xcodeproj/project.pbxproj",
            "build/output.txt",
            "DerivedData/info.plist",
            "scripts/__pycache__/mod.cpython-312.pyc",
            "scripts/mod.pyc",
            "samples/.DS_Store",
        ):
            with self.subTest(bad_file=bad_file):
                root2, tracked2 = self.build_fixture(tracked_files=tracked + [bad_file])
                problems2 = check(root2, tracked_files=tracked2)
                self.assertTrue(any("contract(c):" in p and bad_file in p for p in problems2), problems2)

    def test_d_site_sample_parity_violations_are_reported(self):
        drifted_goal = dict(VALID_SITE_ANNOTATIONS, goal="Different goal")
        root, tracked = self.build_fixture(
            {"site/first-contract/annotations.json": json.dumps(drifted_goal, indent=2)}
        )
        problems = check(root, tracked_files=tracked)
        self.assertTrue(any("contract(d):" in p and "goal" in p for p in problems), problems)

        drifted_ann = json.loads(json.dumps(VALID_SITE_ANNOTATIONS))
        drifted_ann["annotations"][0]["rect"]["x"] = 999
        root2, tracked2 = self.build_fixture(
            {"site/first-contract/annotations.json": json.dumps(drifted_ann, indent=2)}
        )
        problems2 = check(root2, tracked_files=tracked2)
        self.assertTrue(any("contract(d):" in p and "confirmed annotations" in p for p in problems2), problems2)

    def test_e_broken_relative_markdown_link_is_reported_and_deleted_docs_skipped(self):
        root, tracked = self.build_fixture(
            {
                "docs/spec/01.md": (
                    "Broken [missing](nope.md) and `[inline](inline-nope.md)`.\n"
                    "```\n"
                    "[ignored](still-nope.md)\n"
                    "```\n"
                )
            }
        )
        problems = check(root, tracked_files=tracked)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("contract(e):", problems[0])
        self.assertIn("nope.md", problems[0])

        root2, tracked2 = self.build_fixture({"README.md": None, "docs/spec/01.md": "Plain text.\n"})
        self.assertEqual(check(root2, tracked_files=tracked2), [])

    def test_repository_passes(self):
        root = Path(__file__).resolve().parent.parent
        self.assertEqual(check(root), [])


if __name__ == "__main__":
    unittest.main()
