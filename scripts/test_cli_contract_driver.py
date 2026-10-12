"""合成 CLI プロセスを使い、検証ドライバーが契約違反を拒否することを確認する。"""

from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from check_cli_contract import check_contract, compare_json, ContractError, decode_json, SCENARIOS


FAKE_CLI = r'''#!/usr/bin/env python3
import json
import os
from pathlib import Path
import sys

mode = os.environ.get("PATCHLENS_TEST_DRIVER_MODE", "valid")
arguments = sys.argv[1:]
if (len(arguments) != 5 or arguments[0:2] != ["verify", "--project"]
        or arguments[3] != "--screenshot" or not arguments[2] or not Path(arguments[2]).is_dir()):
    print("Invalid input", file=sys.stderr)
    if mode == "error_stdout":
        print("{}")
    sys.exit(3)

project = Path(arguments[2])
fixture = json.loads((project.parent / "response.json").read_text())
payload = fixture["payload"]
if mode == "stderr":
    print("Unexpected log", file=sys.stderr)
if mode == "mutation":
    (project / "project.json").write_text("changed")
if mode == "drift":
    payload["alignment"]["confidence"] += 0.1
print(json.dumps(payload))
sys.exit(3 if mode == "exit" else fixture["exit"])
'''


class CLIContractDriverTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="patchlens-cli-driver-")
        self.addCleanup(self.temporary.cleanup)
        root = Path(self.temporary.name)
        self.binary = root / "fake CLI"
        self.binary.write_text(FAKE_CLI)
        self.binary.chmod(0o700)
        self.fixtures = root / "fixture inputs"
        self.golden = root / "golden"
        self.golden.mkdir()
        for name, exit_code in SCENARIOS.items():
            fixture = self.fixtures / name
            project = fixture / "project.patchlens"
            project.mkdir(parents=True)
            (project / "project.json").write_text("{}")
            (fixture / "screenshot.png").write_bytes(b"synthetic process input")
            status = {0: "satisfied", 1: "violated", 2: "unclear"}[exit_code]
            payload = {
                "contractVersion": "1.0",
                "alignment": {"scale": 1, "confidence": 0.8, "offset": {"x": 0, "y": 0}},
                "unclearRate": 1 if exit_code == 2 else 0,
                "verdicts": [{"annotationID": "A1", "verdict": status,
                              "changedPixelRatio": 0.2, "source": "auto"}],
                "summary": {key: int(key == status) for key in ("satisfied", "violated", "unclear")},
            }
            (self.golden / f"{name}.json").write_text(json.dumps(payload))
            (fixture / "response.json").write_text(json.dumps({"exit": exit_code, "payload": payload}))

    def run_driver(self, mode="valid"):
        with patch.dict(os.environ, {"PATCHLENS_TEST_DRIVER_MODE": mode}), redirect_stdout(io.StringIO()):
            check_contract(self.binary, self.fixtures, self.golden)

    def test_accepts_complete_contract_with_spaces_in_paths(self):
        self.run_driver()

    def test_rejects_process_contract_violations(self):
        for mode, message in [("exit", "exit"), ("stderr", "stderr"),
                              ("error_stdout", "stdout"), ("drift", "differs")]:
            with self.subTest(mode=mode), self.assertRaisesRegex(ContractError, message):
                self.run_driver(mode)

    def test_rejects_project_mutation(self):
        with self.assertRaisesRegex(ContractError, "modified project.json"):
            self.run_driver("mutation")

    def test_missing_committed_golden_fails(self):
        next(self.golden.glob("*.json")).unlink()
        with self.assertRaisesRegex(ContractError, "Golden fixture set"):
            self.run_driver()

    def test_missing_generated_input_fails(self):
        (self.fixtures / "single-all-satisfied/screenshot.png").unlink()
        with self.assertRaisesRegex(ContractError, "Missing input fixture"):
            self.run_driver()

    def test_float_tolerance_does_not_relax_summary_or_types(self):
        compare_json({"alignment": {"scale": 1.019}}, {"alignment": {"scale": 1.0}})
        compare_json({"summary": {"satisfied": 1.0}}, {"summary": {"satisfied": 1}})
        for actual in [True, 1.001]:
            with self.subTest(actual=actual), self.assertRaises(ContractError):
                compare_json({"summary": {"satisfied": actual}}, {"summary": {"satisfied": 1}})
        with self.assertRaises(ContractError):
            compare_json({"alignment": {"scale": True}}, {"alignment": {"scale": 1.0}})

    def test_float_tolerance_does_not_allow_invalid_ranges(self):
        for actual, expected in [(0, 0.01), (-0.001, 0.01)]:
            with self.subTest(actual=actual), self.assertRaises(ContractError):
                compare_json({"alignment": {"scale": actual}}, {"alignment": {"scale": expected}})
        with self.assertRaises(ContractError):
            compare_json({"unclearRate": 1.001}, {"unclearRate": 1})

    def test_rejects_missing_keys_and_reordered_verdicts(self):
        with self.assertRaises(ContractError):
            compare_json({}, {"contractVersion": "1.0"})
        with self.assertRaises(ContractError):
            compare_json(["A2", "A1"], ["A1", "A2"])

    def test_rejects_non_finite_and_duplicate_json_fields(self):
        for value in [b'{"scale": NaN}', b'{"scale": Infinity}', b'{"scale": 1, "scale": 2}']:
            with self.subTest(value=value), self.assertRaises(ContractError):
                decode_json(value)


if __name__ == "__main__":
    unittest.main()
