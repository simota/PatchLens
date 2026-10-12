#!/usr/bin/env python3
"""実 CLI のプロセス契約を、コミット済み golden JSON と照合する。"""

import json
import math
import os
from pathlib import Path
import subprocess
import sys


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


def run_cli(binary, arguments):
    return subprocess.run([str(binary), *map(str, arguments)], capture_output=True, timeout=60)


def check_contract(binary, fixture_root, golden_root=None):
    binary = Path(binary).resolve()
    fixture_root = Path(fixture_root).resolve()
    if golden_root is None:
        golden_root = Path(__file__).resolve().parents[1] / "PatchLensTests/Fixtures/VerifyGoldenFixtures"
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
    ]
    for arguments in invalid_arguments:
        result = run_cli(binary, arguments)
        require(result.returncode == 3,
                f"Invalid input returned {result.returncode}, expected 3; stderr={result.stderr!r}")
        require(not result.stdout, "Invalid input wrote to stdout")
        require(result.stderr.strip(), "Invalid input did not explain its failure on stderr")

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
    print(f"CLI_CONTRACT_TEST: SUCCESS ({len(SCENARIOS)} golden scenarios, {len(invalid_arguments)} invalid inputs)")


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
