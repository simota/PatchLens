"""check_hygiene.py の秘密鍵・トークン・個人パス・見本自己完結性検査の正例・負例テスト。"""

import json
from pathlib import Path
import tempfile
import unittest

from check_hygiene import check

REPO_ROOT = Path(__file__).resolve().parent.parent


class HygieneCheckTests(unittest.TestCase):
    def build_fixture(self, files):
        temp = tempfile.TemporaryDirectory(prefix="patchlens-hygiene-")
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        for rel, content in files.items():
            path = root / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            if isinstance(content, bytes):
                path.write_bytes(content)
            else:
                path.write_text(content, encoding="utf-8")
        return root, sorted(files.keys())

    def _valid_sample_files(self, image_path="images/shot.png", create_image=True):
        files = {
            "samples/Demo.patchlens/project.json": json.dumps(
                {"images": [{"id": "source", "role": "source", "path": image_path}]},
                indent=2,
            ),
            "README.md": "Clean documentation.\n",
        }
        if create_image:
            files["samples/Demo.patchlens/images/shot.png"] = b"\x89PNG\r\n\x1a\n"
        return files

    def test_clean_fixture_passes(self):
        root, tracked = self.build_fixture(self._valid_sample_files())
        self.assertEqual(check(root, tracked_files=tracked), [])

    def test_private_key_header_is_rejected(self):
        files = self._valid_sample_files()
        files["notes.txt"] = "-----" + "BEGIN RSA " + "PRIVATE KEY-----\nabc\n"
        root, tracked = self.build_fixture(files)
        problems = check(root, tracked_files=tracked)
        self.assertTrue(any("private key header" in p for p in problems), problems)

    def test_token_patterns_are_rejected(self):
        samples = [
            ("ghp_" + "A" * 24, "github_classic_token"),
            ("gho_" + "B" * 24, "github_oauth_token"),
            ("github_" + "pat_" + "C" * 24, "github_fine_grained_token"),
            ("AK" + "IA" + "0123456789ABCDEF", "aws_access_key"),
            ("sk-" + "D" * 24, "api_secret_key"),
        ]
        for secret, label in samples:
            with self.subTest(label=label):
                files = self._valid_sample_files()
                files["config.txt"] = f"token = {secret}\n"
                root, tracked = self.build_fixture(files)
                problems = check(root, tracked_files=tracked)
                self.assertTrue(any(label in p for p in problems), problems)

    def test_personal_local_paths_are_rejected_except_exact_allowlist(self):
        bad_paths = [
            "/Us" + "ers/alice/shot.png",
            "/ho" + "me/bob/project/a.png",
            "/pri" + "vate/var/folders/tmp/x.png",
        ]
        for bad in bad_paths:
            with self.subTest(bad=bad):
                files = self._valid_sample_files()
                files["log.txt"] = f"saved to {bad}\n"
                root, tracked = self.build_fixture(files)
                problems = check(root, tracked_files=tracked)
                self.assertTrue(any("hygiene(path):" in p for p in problems), problems)

        allow_path = "/Us" + "ers/someone/Checkout.patchlens"
        files_ok = self._valid_sample_files()
        files_ok["PatchLensTests/PersistenceTests/RecoveryStoreTests.swift"] = (
            f'        store.write(project, originalPath: "{allow_path}")\n'
            f'        XCTAssertEqual(info.originalPath, "{allow_path}")\n'
        )
        root_ok, tracked_ok = self.build_fixture(files_ok)
        self.assertEqual(check(root_ok, tracked_files=tracked_ok), [])

        files_other = self._valid_sample_files()
        files_other["PatchLensTests/PersistenceTests/RecoveryStoreTests.swift"] = (
            f'        let other = "{allow_path}"\n'
        )
        root_other, tracked_other = self.build_fixture(files_other)
        problems_other = check(root_other, tracked_files=tracked_other)
        self.assertTrue(any("hygiene(path):" in p for p in problems_other), problems_other)

    def test_sample_absolute_traversal_and_missing_image_are_rejected(self):
        for bad_path in ("/images/shot.png", "images/../shot.png", "assets/shot.png"):
            with self.subTest(bad_path=bad_path):
                root, tracked = self.build_fixture(self._valid_sample_files(image_path=bad_path))
                problems = check(root, tracked_files=tracked)
                self.assertTrue(any("hygiene(sample):" in p for p in problems), problems)

        root_missing, tracked_missing = self.build_fixture(
            self._valid_sample_files(image_path="images/missing.png", create_image=False)
        )
        problems_missing = check(root_missing, tracked_files=tracked_missing)
        self.assertTrue(any("does not exist" in p for p in problems_missing), problems_missing)

    def test_repository_passes(self):
        self.assertEqual(check(REPO_ROOT), [])


if __name__ == "__main__":
    unittest.main()
