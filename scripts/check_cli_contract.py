#!/usr/bin/env python3
"""実 CLI のプロセス契約（verify / instructions / report）を golden・見本・スキーマと照合する。"""

import json
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from check_schemas import SchemaValidator


SCENARIOS = {
    "single-all-satisfied": 0,
    "single-one-violated": 1,
    "single-unclear-low-confidence": 2,
    "before-after-mixed": 1,
    "before-after-remove-annotation": 0,
}
FLOAT_PATHS = {
    ("alignment", "scale"),
    ("alignment", "confidence"),
    ("alignment", "offset", "x"),
    ("alignment", "offset", "y"),
    ("unclearRate",),
}
FLOAT_TOLERANCE = 0.02  # VerifyGoldenFixtureTests と同じ OS/CPU 間の許容誤差。


class ContractError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise ContractError(message)


def reject_constant(value):
    raise ContractError(f"Non-finite JSON number: {value}")


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, f"Duplicate JSON key: {key}")
        result[key] = value
    return result


def decode_json(data):
    return json.loads(data.decode("utf-8"), parse_constant=reject_constant, object_pairs_hook=unique_object)


def compare_json(actual, expected, path=()):
    label = ".".join(map(str, path)) or "root"
    is_float = path in FLOAT_PATHS or (
        len(path) == 3 and path[0] == "verdicts" and path[2] == "changedPixelRatio"
    )
    if is_float and expected is not None:
        require(type(actual) in (int, float), f"{label}: expected a number")
        require(math.isfinite(actual), f"{label}: expected a finite number")
        if path == ("alignment", "scale"):
            require(actual > 0, f"{label}: scale must be positive")
        elif path[-1] in ("confidence", "unclearRate", "changedPixelRatio"):
            require(0 <= actual <= 1, f"{label}: expected a number between 0 and 1")
        require(math.isclose(actual, expected, rel_tol=0, abs_tol=FLOAT_TOLERANCE),
                f"{label}: {actual!r} differs from golden {expected!r}")
    elif isinstance(expected, dict):
        require(isinstance(actual, dict), f"{label}: expected an object")
        require(actual.keys() == expected.keys(), f"{label}: JSON keys differ from golden")
        for key in expected:
            compare_json(actual[key], expected[key], path + (key,))
    elif isinstance(expected, list):
        require(isinstance(actual, list), f"{label}: expected an array")
        require(len(actual) == len(expected), f"{label}: array length differs from golden")
        for index, (value, reference) in enumerate(zip(actual, expected)):
            compare_json(value, reference, path + (index,))
    elif type(expected) is int:
        # JSON の 1 と 1.0 は同じ整数値。bool や端数を許容せず、件数は誤差なしで比べる。
        require(type(actual) in (int, float) and actual == expected,
                f"{label}: {actual!r} differs from golden {expected!r}")
    else:
        require(type(actual) is type(expected) and actual == expected,
                f"{label}: {actual!r} differs from golden {expected!r}")


def run_cli(binary, arguments, stdin_bytes=None):
    return subprocess.run(
        [str(binary), *map(str, arguments)],
        input=stdin_bytes,
        capture_output=True,
        timeout=60,
    )


def _check_invalid_invocation(binary, arguments, stdin_bytes=None):
    result = run_cli(binary, arguments, stdin_bytes=stdin_bytes)
    require(result.returncode == 3,
            f"Invalid input {arguments!r} returned {result.returncode}, expected 3; stderr={result.stderr!r}")
    require(not result.stdout, f"Invalid input {arguments!r} wrote to stdout")
    require(result.stderr.strip(), f"Invalid input {arguments!r} did not explain its failure on stderr")


def check_instructions_contract(binary, sample_project, site_dir):
    sample_project = Path(sample_project).resolve()
    site_dir = Path(site_dir).resolve()
    project_json = sample_project / "project.json"
    expected_md_path = site_dir / "instructions.md"
    expected_json_path = site_dir / "annotations.json"
    require(project_json.is_file(), f"Missing sample project: {project_json}")
    require(expected_md_path.is_file(), f"Missing site instructions: {expected_md_path}")
    require(expected_json_path.is_file(), f"Missing site annotations: {expected_json_path}")

    expected_md = expected_md_path.read_text(encoding="utf-8").rstrip("\n")
    expected_json = decode_json(expected_json_path.read_bytes())
    original_project = project_json.read_bytes()

    md_result = run_cli(binary, ["instructions", "--project", sample_project, "--format", "markdown"])
    require(md_result.returncode == 0,
            f"instructions(markdown): exit {md_result.returncode}, expected 0; stderr={md_result.stderr!r}")
    require(not md_result.stderr, "instructions(markdown): wrote to stderr")
    actual_md = md_result.stdout.decode("utf-8").rstrip("\n")
    require(actual_md == expected_md, "instructions(markdown): stdout differs from site/first-contract/instructions.md")
    require(project_json.read_bytes() == original_project, "instructions(markdown): CLI modified project.json")

    json_result = run_cli(binary, ["instructions", "--project", sample_project, "--format", "json"])
    require(json_result.returncode == 0,
            f"instructions(json): exit {json_result.returncode}, expected 0; stderr={json_result.stderr!r}")
    require(not json_result.stderr, "instructions(json): wrote to stderr")
    actual_json = decode_json(json_result.stdout)
    require(actual_json == expected_json,
            "instructions(json): stdout differs from site/first-contract/annotations.json")
    require(project_json.read_bytes() == original_project, "instructions(json): CLI modified project.json")

    prompt_result = run_cli(binary, ["instructions", "--project", sample_project, "--format", "prompt"])
    require(prompt_result.returncode == 0,
            f"instructions(prompt): exit {prompt_result.returncode}, expected 0; stderr={prompt_result.stderr!r}")
    require(not prompt_result.stderr, "instructions(prompt): wrote to stderr")
    prompt_text = prompt_result.stdout.decode("utf-8")
    require("annotated.png" in prompt_text, "instructions(prompt): missing annotated.png reference")
    require(expected_md in prompt_text, "instructions(prompt): does not embed instructions.md content")
    require("```markdown\n" in prompt_text, "instructions(prompt): missing markdown code fence")
    require(project_json.read_bytes() == original_project, "instructions(prompt): CLI modified project.json")
    print("PASS instructions (markdown/json/prompt)")


def check_report_contract(binary, sample_project, schema_dir):
    sample_project = Path(sample_project).resolve()
    schema_dir = Path(schema_dir).resolve()
    project_json = sample_project / "project.json"
    schema_path = schema_dir / "agent_report_check.schema.json"
    require(project_json.is_file(), f"Missing sample project: {project_json}")
    require(schema_path.is_file(), f"Missing report schema: {schema_path}")

    validator = SchemaValidator(schema_dir)
    original_project = project_json.read_bytes()

    with tempfile.TemporaryDirectory(prefix="patchlens-report-contract-") as temp_dir:
        complete_report = Path(temp_dir) / "complete.md"
        complete_report.write_text("A1: changed\nA2: changed\nA3: untouched\n", encoding="utf-8")

        missing_id_report = Path(temp_dir) / "missing_id.md"
        missing_id_report.write_text("A1: changed\nA3: untouched\n", encoding="utf-8")

        clean_result = run_cli(
            binary,
            ["report", "--project", sample_project, "--report", complete_report, "--format", "json"],
        )
        require(clean_result.returncode == 0,
                f"report(complete): exit {clean_result.returncode}, expected 0; stderr={clean_result.stderr!r}")
        require(not clean_result.stderr, "report(complete): wrote to stderr")
        clean_payload = decode_json(clean_result.stdout)
        clean_errors = validator.validate(clean_payload, schema_path, label="report(complete)")
        require(not clean_errors, f"report(complete): schema errors: {clean_errors}")
        require(clean_payload["summary"]["needsAttention"] == 0,
                f"report(complete): expected needsAttention == 0, got {clean_payload['summary']}")
        require(clean_payload["followUp"] is None, "report(complete): expected followUp to be null")
        require(project_json.read_bytes() == original_project, "report(complete): CLI modified project.json")

        missing_result = run_cli(
            binary,
            ["report", "--project", sample_project, "--report", missing_id_report, "--format", "json"],
        )
        require(missing_result.returncode == 1,
                f"report(missing-id): exit {missing_result.returncode}, expected 1; stderr={missing_result.stderr!r}")
        require(not missing_result.stderr, "report(missing-id): wrote to stderr")
        missing_payload = decode_json(missing_result.stdout)
        missing_errors = validator.validate(missing_payload, schema_path, label="report(missing-id)")
        require(not missing_errors, f"report(missing-id): schema errors: {missing_errors}")
        require(missing_payload["summary"]["needsAttention"] >= 1,
                f"report(missing-id): expected needsAttention >= 1, got {missing_payload['summary']}")
        a2_items = [item for item in missing_payload["items"] if item["id"] == "A2"]
        require(len(a2_items) == 1 and a2_items[0]["claim"] == "missing" and "notReported" in a2_items[0]["issues"],
                f"report(missing-id): expected A2 to be missing/notReported, got {a2_items!r}")
        require(isinstance(missing_payload["followUp"], str) and bool(missing_payload["followUp"].strip()),
                "report(missing-id): expected non-empty followUp message")
        require(project_json.read_bytes() == original_project, "report(missing-id): CLI modified project.json")

    print("PASS report (complete/missing-id)")


def check_contract(binary, fixture_root, golden_root=None, sample_project=None, site_dir=None, schema_dir=None):
    binary = Path(binary).resolve()
    fixture_root = Path(fixture_root).resolve()
    repo_root = Path(__file__).resolve().parents[1]
    if golden_root is None:
        golden_root = repo_root / "PatchLensTests/Fixtures/VerifyGoldenFixtures"
    if sample_project is None:
        sample_project = repo_root / "samples/FirstContract.patchlens"
    if site_dir is None:
        site_dir = repo_root / "site/first-contract"
    if schema_dir is None:
        schema_dir = repo_root / "docs/schemas"
    golden_root = Path(golden_root)
    require(binary.is_file() and os.access(binary, os.X_OK), f"CLI executable missing: {binary}")
    require({path.stem for path in golden_root.glob("*.json")} == set(SCENARIOS),
            "Golden fixture set differs from the required CLI scenarios")

    # 対象を指定しない呼び出しから実ファイルの読み込み失敗まで、error は stdout を汚さない。
    missing = fixture_root / "missing project.patchlens"
    invalid_arguments = [
        [],
        ["unknown"],
        ["verify"],
        ["verify", "--project", "", "--screenshot", "missing.png"],
        ["verify", "--project", "--screenshot", "--screenshot", "missing.png"],
        ["verify", "--project", missing, "--screenshot", "missing.png"],
        ["instructions"],
        ["instructions", "--project", sample_project, "--format", "xml"],
        ["instructions", "--project", missing],
        ["report"],
        ["report", "--project", sample_project],
        ["report", "--project", sample_project, "--report", "-", "--format", "xml"],
        ["report", "--project", missing, "--report", "-"],
    ]
    for arguments in invalid_arguments:
        _check_invalid_invocation(binary, arguments, stdin_bytes=b"" if "-" in arguments else None)

    for scenario, expected_exit in SCENARIOS.items():
        root = fixture_root / scenario
        project = root / "project.patchlens"
        screenshot = root / "screenshot.png"
        project_json = project / "project.json"
        require(project_json.is_file() and screenshot.is_file(), f"Missing input fixture: {scenario}")
        original_project = project_json.read_bytes()
        expected = decode_json((golden_root / f"{scenario}.json").read_bytes())
        result = run_cli(binary, ["verify", "--project", project, "--screenshot", screenshot])
        require(result.returncode == expected_exit,
                f"{scenario}: exit {result.returncode}, expected {expected_exit}; stderr={result.stderr!r}")
        require(not result.stderr, f"{scenario}: successful grading wrote to stderr")
        compare_json(decode_json(result.stdout), expected)
        require(project_json.read_bytes() == original_project, f"{scenario}: CLI modified project.json")
        print(f"PASS {scenario} (exit {expected_exit})")

    check_instructions_contract(binary, sample_project, site_dir)
    check_report_contract(binary, sample_project, schema_dir)

    print(
        f"CLI_CONTRACT_TEST: SUCCESS ({len(SCENARIOS)} golden scenarios, "
        f"instructions, report, {len(invalid_arguments)} invalid inputs)"
    )


def main():
    if len(sys.argv) != 3:
        print("usage: check_cli_contract.py <patchlens-binary> <fixture-packages>", file=sys.stderr)
        return 2
    try:
        check_contract(sys.argv[1], sys.argv[2])
    except (ContractError, OSError, ValueError, subprocess.TimeoutExpired) as error:
        print(f"CLI_CONTRACT_TEST: FAILED: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
