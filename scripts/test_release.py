import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parent / "release.sh"
FAKE_TOOL = """#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
name, args = Path(sys.argv[0]).name, sys.argv[1:]
with open(os.environ["CALLS"], "a") as log:
    log.write(" ".join([name, *args]) + "\\n")
if name == "ditto":
    Path(args[-1]).write_bytes(b"archive")
elif name == "plutil":
    if args[-1] == "-":
        print(json.load(sys.stdin)[args[1]])
    else:
        print(os.environ["APP_VERSION"])
elif args[:2] == ["notarytool", "submit"]:
    print(json.dumps({"id": "submission-1", "status": os.environ["NOTARY_STATUS"]}))
elif name == "spctl":
    sys.exit(int(os.environ["SPCTL_EXIT"]))
"""


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        (self.root / "scripts").mkdir()
        self.script = shutil.copy(SCRIPT, self.root / "scripts/release.sh")
        (self.root / "project.yml").write_text('settings:\n  base:\n    MARKETING_VERSION: "1.2.3"\n')
        self.app = self.root / "PatchLens.app"
        self.app.mkdir()
        self.output = self.root / "dist"
        self.calls = self.root / "calls.txt"
        self.calls.touch()
        tools = self.root / "tools"
        tools.mkdir()
        for name in ("ditto", "plutil", "xcrun", "spctl"):
            (tools / name).write_text(FAKE_TOOL)
            (tools / name).chmod(0o755)
        self.environment = {
            **os.environ, "PATH": f"{tools}{os.pathsep}{os.environ['PATH']}", "CALLS": str(self.calls),
            "APP_VERSION": "1.2.3", "NOTARY_STATUS": "Accepted", "SPCTL_EXIT": "0",
            "NOTARY_KEY_PATH": "key.p8", "NOTARY_KEY_ID": "KEY", "NOTARY_ISSUER_ID": "ISSUER",
        }

    def run_script(self, *arguments, **environment):
        return subprocess.run([self.script, *map(str, arguments)], env={**self.environment, **environment},
                              capture_output=True, text=True)

    def package(self, **environment):
        return self.run_script("package", self.app, self.output, **environment)

    def git(self, *arguments):
        subprocess.run(["git", "-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@example.invalid",
                        "-c", "commit.gpgsign=false", *arguments], check=True, capture_output=True)

    def test_accepted_app_is_stapled_before_it_is_archived_with_its_checksum(self):
        result = self.package()
        self.assertEqual(result.returncode, 0, result.stderr)
        archive = self.output / "PatchLens-1.2.3.zip"
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        self.assertEqual((self.output / "PatchLens-1.2.3.zip.sha256").read_text().split(), [digest, archive.name])
        calls = self.calls.read_text().splitlines()
        staple = next(i for i, call in enumerate(calls) if call.startswith("xcrun stapler staple"))
        final_archive = next(i for i, call in enumerate(calls) if call.endswith(str(archive)))
        self.assertLess(staple, final_archive)

    def test_rejected_notarization_reports_its_log_and_leaves_no_archive(self):
        result = self.package(NOTARY_STATUS="Invalid")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("submission-1 finished as Invalid", result.stderr)
        self.assertIn("xcrun notarytool log submission-1", self.calls.read_text())
        self.assertEqual(list(self.output.iterdir()), [])

    def test_app_refused_by_gatekeeper_leaves_no_archive(self):
        self.assertNotEqual(self.package(SPCTL_EXIT="3").returncode, 0)
        self.assertEqual(list(self.output.iterdir()), [])

    def test_app_of_another_version_is_not_submitted(self):
        result = self.package(APP_VERSION="1.2.2")
        self.assertIn("project.yml says 1.2.3", result.stderr)
        self.assertNotIn("notarytool", self.calls.read_text())

    def test_tag_must_match_the_project_version(self):
        self.git("init", "-q", "-b", "main")
        self.git("commit", "-q", "--allow-empty", "-m", "base")
        self.assertEqual(self.run_script("check-tag", "v1.2.3", "main").returncode, 0)
        self.assertIn("does not match", self.run_script("check-tag", "v1.2.4", "main").stderr)

    def test_tagged_commit_must_be_on_the_branch(self):
        self.git("init", "-q", "-b", "main")
        self.git("commit", "-q", "--allow-empty", "-m", "base")
        self.git("switch", "-q", "-c", "feature")
        self.git("commit", "-q", "--allow-empty", "-m", "unmerged")
        self.assertIn("is not on main", self.run_script("check-tag", "v1.2.3", "main").stderr)


if __name__ == "__main__":
    unittest.main()
