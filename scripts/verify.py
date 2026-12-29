#!/usr/bin/env python3
"""変更に応じた検証を実行し、検証済み・失敗・未実行を作業ツリーの版と対応付けて報告する。

  make verify                 差分（未コミット + 未追跡 + upstream からのコミット）に関係する検査
  make verify ARGS=--all      実行環境で動く全検査
  make verify-status          直近の結果が現在の作業ツリーに対して有効かを表示

各検査の本体は Makefile のターゲット。完全なログは build/verify/logs/、結果は
build/verify/result.json。終了コード: 0 = 対象の検査がすべて成功、1 = 失敗あり、
2 = 失敗はないが実行できなかった検査がある（未検証として扱う）。
"""

import argparse
import fnmatch
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "build" / "verify"
SWIFT_SOURCES = ("PatchLens/*", "PatchLensTests/*", "PatchLensUITests/*", "PatchLensVerifyCLI/*", "project.yml")


class Check:
    def __init__(self, name, target, patterns, requires=None, where=None):
        self.name = name
        self.target = target
        self.patterns = patterns
        self.requires = requires  # 実行に必要なコマンド
        self.where = where  # 実行できない環境での実行先

    def affected(self, changed):
        return any(fnmatch.fnmatch(path, pattern) for path in changed for pattern in self.patterns)


CHECKS = [
    Check("references", "references-check", ["*"]),
    Check("repo-contracts", "repo-contracts-check", ["*"]),
    Check("hygiene", "hygiene-check", ["*"]),
    Check("schemas", "schema-check",
          ["docs/schemas/*", "docs/examples/*", "PatchLens/Models/*", "PatchLens/Services/*Renderer*",
           "samples/*", "site/*", "scripts/check_schemas.py", "scripts/test_schemas.py",
           "scripts/*validation*.py", "scripts/validate_export.py"]),
    Check("architecture", "architecture-check",
          ["PatchLens/*", "PatchLensVerifyCLI/*", "scripts/*architecture*"]),
    Check("export-validation", "export-validation-test",
          ["scripts/validate_export.py", "scripts/*validation*.py", "scripts/review_test_fixtures.py",
           "artifacts/promo/assets/export/*", "samples/*", "site/*"]),
    Check("review", "review-test",
          ["scripts/review_*", "scripts/test_review_*", "scripts/validate_export.py",
           "scripts/png_validation.py"]),
    Check("cli-driver", "cli-driver-test", ["scripts/*cli_contract*"]),
    Check("verify-runner", "verify-test", ["scripts/verify.py", "scripts/test_verify.py", "Makefile"]),
    Check("distribution-signing", "distribution-signing-test",
          ["scripts/*sign*", "scripts/distribution-preflight.sh", "scripts/release-check.sh"]),
    Check("release", "release-test",
          ["scripts/release.sh", "scripts/test_release.py", "project.yml", "Makefile"]),
    Check("portable-swift", "portable-swift-test",
          ["PatchLens/*.swift", "PatchLensTests/*.swift", "scripts/portable-swift-test.sh",
           "scripts/portable_swift/*"],
          requires="swift", where="any machine with a Swift toolchain (set SWIFT_BIN)"),
    Check("macos-xctest", "test", list(SWIFT_SOURCES),
          requires="xcodebuild", where="macOS with Xcode (`make test`, CI job `test`)"),
    Check("macos-cli-contract", "cli-test",
          ["PatchLens/Services/*", "PatchLens/Models/*", "PatchLensVerifyCLI/*",
           "PatchLensTests/Fixtures/VerifyGoldenFixtures/*", "scripts/check_cli_contract.py", "project.yml"],
          requires="xcodebuild", where="macOS with Xcode (`make cli-test`, CI job `test`)"),
]

FAILURE_LINE = re.compile(
    r"(FAIL|ERROR|Error|error:|Traceback|AssertionError|_CHECK: FAILED|not ok|failed|No such file)"
    r"|^\S+:\d+:"
)


def git(*args, check=True):
    result = subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True)
    if check and result.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)}: {result.stderr.decode(errors='replace').strip()}")
    return result.stdout


BASE_REFS = ("origin/HEAD", "origin/main", "main")


def integration_base(explicit=None):
    """変更点を測る起点。追跡ブランチ (@{upstream}) は使わない: push 済みの作業ブランチでは
    HEAD と同じになり、未マージの変更がすべて「変更なし」に見えるため。"""
    for ref in ((explicit,) if explicit else BASE_REFS):
        out = subprocess.run(["git", "-C", str(ROOT), "merge-base", "HEAD", ref], capture_output=True)
        if out.returncode == 0:
            return out.stdout.decode().strip()
    if explicit:
        raise SystemExit(f"verify: cannot find merge-base of HEAD and {explicit!r}")
    return None


def changed_files(base):
    names = set(git("diff", "--name-only", "-z", "HEAD").decode().split("\0"))
    names |= set(git("ls-files", "--others", "--exclude-standard", "-z").decode().split("\0"))
    if base:
        names |= set(git("diff", "--name-only", "-z", f"{base}..HEAD").decode().split("\0"))
    return sorted(n for n in names if n)


def fingerprint():
    """HEAD + 追跡ファイルの差分 + 未追跡ファイルの内容。どれかが変われば別の値になる。"""
    digest = hashlib.sha256()
    digest.update(git("rev-parse", "HEAD"))
    digest.update(git("diff", "HEAD", "--binary"))
    for name in sorted(git("ls-files", "--others", "--exclude-standard", "-z").decode().split("\0")):
        path = ROOT / name
        if name and path.is_file():
            digest.update(name.encode() + b"\0" + path.read_bytes())
    return digest.hexdigest()[:16]


def excerpt(log_text, limit=40):
    lines = log_text.splitlines()
    hits = [i for i, line in enumerate(lines) if FAILURE_LINE.search(line)]
    if not hits:
        chosen = list(range(max(0, len(lines) - limit), len(lines)))
    else:
        chosen = sorted({j for i in hits for j in range(max(0, i - 2), min(len(lines), i + 6))})
    shown = [lines[i] for i in chosen[:limit]]
    omitted = len(chosen) - len(shown)
    if omitted > 0:
        shown.append(f"... {omitted} more matching lines in the log")
    return shown


def available(command):
    if shutil.which(command):
        return True
    # portable-swift-test.sh は SWIFT_BIN の toolchain も使う
    swift_bin = os.environ.get("SWIFT_BIN")
    return command == "swift" and bool(swift_bin) and (Path(swift_bin) / "swift").is_file()


def run_check(check):
    log_path = OUT / "logs" / f"{check.name}.log"
    started = time.monotonic()
    proc = subprocess.run(
        ["make", "--no-print-directory", "-C", str(ROOT), check.target],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    )
    elapsed = time.monotonic() - started
    text = proc.stdout.decode("utf-8", errors="replace")
    log_path.write_text(text, encoding="utf-8")
    status = "PASS" if proc.returncode == 0 else "FAIL"
    return {
        "check": check.name, "status": status, "command": f"make {check.target}",
        "exit_code": proc.returncode, "seconds": round(elapsed, 1),
        "log": log_path.relative_to(ROOT).as_posix(),
        "excerpt": excerpt(text) if status == "FAIL" else [],
    }


def verify(args):
    OUT.joinpath("logs").mkdir(parents=True, exist_ok=True)
    base = None if args.all else integration_base(args.base)
    if not args.all and base is None:
        # 比較の起点が分からないときは、変更なしと見なさず全検査を実行する。
        print(f"verify: no integration branch found ({', '.join(BASE_REFS)}); running every check")
        args.all = True
    changed = changed_files(base)
    print_before = fingerprint()
    results = []
    for check in CHECKS:
        if not args.all and not check.affected(changed):
            results.append({"check": check.name, "status": "NOT_AFFECTED"})
            continue
        if check.requires and not available(check.requires):
            results.append({
                "check": check.name, "status": "NOT_RUN", "command": f"make {check.target}",
                "reason": f"`{check.requires}` is not available here; runs on {check.where}",
            })
            continue
        results.append(run_check(check))
    print_after = fingerprint()

    failed = [r for r in results if r["status"] == "FAIL"]
    not_run = [r for r in results if r["status"] == "NOT_RUN"]
    passed = [r for r in results if r["status"] == "PASS"]
    if print_before != print_after:
        overall = "FAIL"
        note = "the working tree changed while checks ran; results do not describe one version"
    elif failed:
        overall, note = "FAIL", ""
    elif not_run:
        overall, note = "INCOMPLETE", "unverified: " + ", ".join(r["check"] for r in not_run)
    elif not passed:
        overall, note = "PASS", "no checks were affected by the changes"
    else:
        overall, note = "PASS", ""

    record = {
        "overall": overall, "fingerprint": print_after, "head": git("rev-parse", "HEAD").decode().strip(),
        "base": base, "mode": "all" if args.all else "changed", "changed_files": changed,
        "results": results, "note": note,
        "finished_at": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
    }
    (OUT / "result.json").write_text(json.dumps(record, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    print(f"changed files: {len(changed)}" + (f" (since {base[:12]})" if base else ""))
    for r in results:
        if r["status"] == "NOT_AFFECTED":
            continue
        line = f"  {r['status']:<8} {r['check']:<20}"
        if "seconds" in r:
            line += f" {r['seconds']:>6.1f}s  {r['command']}"
        if r["status"] == "NOT_RUN":
            line += f" {r['command']} — {r['reason']}"
        print(line)
        if r["status"] == "FAIL":
            for text in r["excerpt"]:
                print(f"      | {text}")
            print(f"      full log: {r['log']}")
    skipped = [r["check"] for r in results if r["status"] == "NOT_AFFECTED"]
    if skipped:
        print(f"  not affected by the changes: {', '.join(skipped)} (use ARGS=--all to run them)")
    summary = f"VERIFY: {overall} fingerprint={print_after} passed={len(passed)} failed={len(failed)} not_run={len(not_run)}"
    print(summary + (f" — {note}" if note else ""))
    return {"PASS": 0, "FAIL": 1, "INCOMPLETE": 2}[overall]


def status(_args):
    path = OUT / "result.json"
    if not path.is_file():
        print("VERIFY-STATUS: NONE — no recorded result; run `make verify`")
        return 1
    record = json.loads(path.read_text(encoding="utf-8"))
    current = fingerprint()
    if record.get("fingerprint") != current:
        print(f"VERIFY-STATUS: STALE — recorded {record.get('overall')} for {record.get('fingerprint')}, "
              f"working tree is now {current}; run `make verify` again")
        return 1
    print(f"VERIFY-STATUS: CURRENT — {record['overall']} for {current} ({record['mode']}, {record['finished_at']})"
          + (f" — {record['note']}" if record.get("note") else ""))
    return {"PASS": 0, "FAIL": 1, "INCOMPLETE": 2}[record["overall"]]


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--all", action="store_true", help="run every check this machine can run")
    parser.add_argument("--base", metavar="REF", help="compare against REF instead of origin/HEAD / origin/main / main")
    parser.add_argument("--status", action="store_true", help="report whether the last result matches the working tree")
    args = parser.parse_args(argv)
    os.chdir(ROOT)
    return status(args) if args.status else verify(args)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
