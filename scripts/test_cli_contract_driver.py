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

REPO_ROOT = Path(__file__).resolve().parent.parent

FAKE_CLI = r'''#!/usr/bin/env python3
import json
import os
from pathlib import Path
import sys

mode = os.environ.get("PATCHLENS_TEST_DRIVER_MODE", "valid")
site_dir = Path(os.environ["PATCHLENS_TEST_SITE_DIR"])
arguments = sys.argv[1:]


def fail(message="Invalid input"):
    print(message, file=sys.stderr)
    if mode == "error_stdout":
        print("{}")
    sys.exit(3)


if not arguments:
    fail()

subcommand = arguments[0]

if subcommand == "verify":
    if (len(arguments) != 5 or arguments[1] != "--project"
            or arguments[3] != "--screenshot" or not arguments[2] or not Path(arguments[2]).is_dir()):
        fail()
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

elif subcommand == "instructions":
    opts = {}
    i = 1
    while i < len(arguments):
        flag = arguments[i]
        if flag not in ("--project", "--format") or i + 1 >= len(arguments):
            fail()
        opts[flag] = arguments[i + 1]
        i += 2
    project = Path(opts.get("--project", ""))
    fmt = opts.get("--format", "markdown")
    if not opts.get("--project") or not project.is_dir() or fmt not in ("markdown", "json", "prompt"):
        fail()
    if mode == "instructions_mutation":
        (project / "project.json").write_text("changed")
    if mode == "instructions_stderr":
        print("Unexpected instructions log", file=sys.stderr)
    md = (site_dir / "instructions.md").read_text(encoding="utf-8")
    ann = (site_dir / "annotations.json").read_text(encoding="utf-8")
    if fmt == "markdown":
        print("DRIFTED\n" + md if mode == "instructions_md_drift" else md)
    elif fmt == "json":
        data = json.loads(ann)
        if mode == "instructions_json_drift":
            data["goal"] = "drifted"
        print(json.dumps(data))
    else:
        if mode == "instructions_prompt_drift":
            print("Missing fence and image")
        else:
            print(f"I attached `annotated.png`.\n\n```markdown\n{md.rstrip()}\n```")
    sys.exit(1 if mode == "instructions_exit" else 0)

elif subcommand == "report":
    opts = {}
    i = 1
    while i < len(arguments):
        flag = arguments[i]
        if flag not in ("--project", "--report", "--format") or i + 1 >= len(arguments):
            fail()
        opts[flag] = arguments[i + 1]
        i += 2
    project = Path(opts.get("--project", ""))
    report_path = opts.get("--report", "")
    fmt = opts.get("--format", "text")
    if not opts.get("--project") or not project.is_dir() or not report_path or fmt not in ("text", "json"):
        fail()
    if mode == "report_mutation":
        (project / "project.json").write_text("changed")
    if mode == "report_stderr":
        print("Unexpected report log", file=sys.stderr)
    text = sys.stdin.read() if report_path == "-" else Path(report_path).read_text(encoding="utf-8")
    has_a2 = "A2:" in text
    if has_a2:
        payload = {
            "contractVersion": "1.0",
            "kind": "patchlens-agent-report-check",
            "summary": {"items": 3, "reported": 3, "needsAttention": 0, "strayReferences": 0},
            "items": [
                {"id": "A1", "role": "change", "claim": "changed", "issues": [], "evidence": [{"line": 1, "text": "A1: changed"}]},
                {"id": "A2", "role": "change", "claim": "changed", "issues": [], "evidence": [{"line": 2, "text": "A2: changed"}]},
                {"id": "A3", "role": "constraint", "claim": "unchanged", "issues": [], "evidence": [{"line": 3, "text": "A3: untouched"}]},
            ],
            "strayReferences": [],
            "followUp": None,
        }
        exit_code = 0
    else:
        payload = {
            "contractVersion": "1.0",
            "kind": "patchlens-agent-report-check",
            "summary": {"items": 3, "reported": 2, "needsAttention": 1, "strayReferences": 0},
            "items": [
                {"id": "A1", "role": "change", "claim": "changed", "issues": [], "evidence": [{"line": 1, "text": "A1: changed"}]},
                {"id": "A2", "role": "change", "claim": "missing", "issues": ["notReported"], "evidence": []},
                {"id": "A3", "role": "constraint", "claim": "unchanged", "issues": [], "evidence": [{"line": 2, "text": "A3: untouched"}]},
            ],
            "strayReferences": [],
            "followUp": "Please report on A2.",
        }
        exit_code = 1
    if mode == "report_schema_error":
        payload["unexpectedKey"] = True
    if mode == "report_bad_exit":
        exit_code = 0 if not has_a2 else 1
    print(json.dumps(payload))
    sys.exit(exit_code)

else:
    fail(f"Unknown subcommand: {subcommand}")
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
        self.sample_project = root / "sample project.patchlens"
        self.sample_project.mkdir()
        (self.sample_project / "project.json").write_text('{"schemaVersion": "1.5.0"}\n', encoding="utf-8")
        self.site_dir = root / "site dir"
        self.site_dir.mkdir()
        (self.site_dir / "instructions.md").write_text("# UI Change Request\n\n## Changes\n- A1\n", encoding="utf-8")
        (self.site_dir / "annotations.json").write_text(
            json.dumps({"schemaVersion": "1.5.0", "goal": "Clean goal", "annotations": []}),
            encoding="utf-8",
        )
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
        env = {
            "PATCHLENS_TEST_DRIVER_MODE": mode,
            "PATCHLENS_TEST_SITE_DIR": str(self.site_dir),
        }
        with patch.dict(os.environ, env), redirect_stdout(io.StringIO()):
            check_contract(
                self.binary,
                self.fixtures,
                self.golden,
                sample_project=self.sample_project,
                site_dir=self.site_dir,
                schema_dir=REPO_ROOT / "docs/schemas",
            )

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

    def test_rejects_instructions_contract_violations(self):
        cases = [
            ("instructions_md_drift", "instructions.md"),
            ("instructions_json_drift", "annotations.json"),
            ("instructions_prompt_drift", "annotated.png"),
            ("instructions_stderr", "stderr"),
            ("instructions_exit", "exit"),
            ("instructions_mutation", "modified project.json"),
        ]
        for mode, message in cases:
            with self.subTest(mode=mode), self.assertRaisesRegex(ContractError, message):
                self.run_driver(mode)

    def test_rejects_report_contract_violations(self):
        cases = [
            ("report_schema_error", "schema errors"),
            ("report_bad_exit", "exit"),
            ("report_stderr", "stderr"),
            ("report_mutation", "modified project.json"),
        ]
        for mode, message in cases:
            with self.subTest(mode=mode), self.assertRaisesRegex(ContractError, message):
                self.run_driver(mode)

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
