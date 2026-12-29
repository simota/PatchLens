#!/usr/bin/env python3
"""コード・コメント・文書の中の参照先が実在することを検査する。

対象: 仕様番号（docs/spec/NN）、リポジトリ内パス、Swift ファイル名、`make` ターゲット、
定義元のない要件・工程ラベル（UX-1、FR-007、R-5、フェーズ3、S9 で実装 など）。
文書やコードを削除・改名したときに、古い参照がコメントや仕様へ残るのを防ぐ。
"""

from pathlib import Path
import re
import subprocess
import sys

TEXT_SUFFIXES = (".swift", ".py", ".sh", ".cjs", ".js", ".md", ".yml", ".yaml", ".html")
TEXT_NAMES = ("Makefile",)
SKIP_PREFIXES = (
    "artifacts/promo/source/",  # 動画制作用の独立したプロジェクト
)
# 合成リポジトリのパスを文字列として持つ検査スクリプトのテスト
SKIP_FILE = re.compile(r"scripts/test_[\w]+\.(py|cjs)$")
TOP_DIRS = (
    "docs", "scripts", "PatchLens", "PatchLensTests", "PatchLensUITests",
    "PatchLensVerifyCLI", "samples", "site", "artifacts",
)
ROOT_FILES = (
    "README.md", "CLAUDE.md", "AGENTS.md", "CONTRIBUTING.md", "SECURITY.md",
    "PRIVACY.md", "ASSET_PROVENANCE.md",
)
# git 管理外の生成先。存在しなくても参照してよい。
GENERATED_PREFIXES = ("build/", "fixtures/", "artifacts/screenshots", "artifacts/toolchain.txt")

SPEC_DIR = "docs/spec"
SPEC_REF = re.compile(r"(?<![\w/])(?:docs/)?spec/((?:\d{2})(?:/\d{2})*)(?:_[A-Za-z0-9_]+\.md)?")
PATH_REF = re.compile(
    r"(?<![A-Za-z0-9_./-])((?:" + "|".join(TOP_DIRS) + r")/[A-Za-z0-9_./+@-]*[A-Za-z0-9_/])"
)
ROOT_FILE_REF = re.compile(r"(?<![A-Za-z0-9_/.-])(" + "|".join(re.escape(n) for n in ROOT_FILES) + r")\b")
SWIFT_FILE_REF = re.compile(r"(?<![A-Za-z0-9_/+.-])([A-Z][A-Za-z0-9_+]*\.swift)\b")
MAKE_REF = re.compile(r"(?:`|^\s*(?:\$ )?)make ([a-z][a-z0-9-]*)\b")
# 要件・工程・スプリントのラベル。定義元（docs/ の見出し）がなければ意味を失った参照。
LABEL_REF = re.compile(r"\b(?:UX|FR|NFR)-\d+\b|\b[RM]-\d+\b|フェーズ ?\d+|\bS\d+ で実装")
XCODE_TEST_ID = re.compile(r"PatchLens(?:UI)?Tests/[A-Z]\w*(?:/\w+)?$")


def list_files(root):
    try:
        # 追跡済み + 未追跡（.gitignore 対象外）。コミット前の作業ツリーも同じ基準で判定する。
        out = subprocess.run(
            ["git", "-C", str(root), "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
            check=True, capture_output=True,
        ).stdout.decode("utf-8")
        files = [f for f in out.split("\0") if f]
    except (OSError, subprocess.CalledProcessError):
        files = [p.relative_to(root).as_posix() for p in root.rglob("*") if p.is_file() and ".git" not in p.parts]
    return sorted(f for f in files if (root / f).is_file())


def make_targets(root):
    makefile = root / "Makefile"
    if not makefile.is_file():
        return set()
    return set(re.findall(r"^([A-Za-z0-9_-]+):", makefile.read_text(encoding="utf-8"), re.M))


def defined_labels(root, files):
    """docs/ の Markdown 見出しに現れるラベル（定義元）。"""
    labels = set()
    for rel in files:
        if rel.startswith("docs/") and rel.endswith(".md"):
            for line in (root / rel).read_text(encoding="utf-8", errors="replace").splitlines():
                if line.startswith("#"):
                    labels.update(m.group(0) for m in LABEL_REF.finditer(line))
    return labels


def comment_part(rel, line):
    """ラベル規則はコードのコメントと文書にだけ適用する（テストデータの "M-4" などを除く）。"""
    if rel.endswith((".swift", ".js", ".cjs")):
        index = line.find("//")
        return line[index:] if index >= 0 else ""
    if rel.endswith((".py", ".sh", ".yml", ".yaml")) or rel.endswith("Makefile"):
        index = line.find("#")
        return line[index:] if index >= 0 else ""
    return line


def is_scanned(rel):
    if rel.startswith(SKIP_PREFIXES) or SKIP_FILE.match(rel):
        return False
    return rel.endswith(TEXT_SUFFIXES) or Path(rel).name in TEXT_NAMES


def check(root, files=None):
    root = Path(root)
    files = list_files(root) if files is None else sorted(files)
    tracked = set(files)
    dirs = {Path(f).parents[i].as_posix() for f in files for i in range(len(Path(f).parents) - 1)}
    basenames = {Path(f).name for f in files}
    specs = {m.group(1) for f in files if (m := re.match(SPEC_DIR + r"/(\d{2})_", f))}
    targets = make_targets(root)
    labels = defined_labels(root, files)
    problems = []

    def report(rel, lineno, kind, token, hint):
        problems.append(f"{rel}:{lineno}: {kind} {token!r} — {hint}")

    for rel in files:
        if not is_scanned(rel):
            continue
        text = (root / rel).read_text(encoding="utf-8", errors="replace")
        for lineno, line in enumerate(text.splitlines(), 1):
            for m in SPEC_REF.finditer(line):
                for number in m.group(1).split("/"):
                    if number not in specs:
                        report(rel, lineno, "spec", f"spec/{number}",
                               f"{SPEC_DIR}/{number}_*.md does not exist (existing: {', '.join(sorted(specs))})")
            for m in PATH_REF.finditer(line):
                target = m.group(1).rstrip(".")
                if re.match(SPEC_DIR + r"/(\d{2}(/\d{2})*|NN)$", target) or XCODE_TEST_ID.match(target):
                    continue
                # 「site/sample」のような散文の斜線を除き、拡張子・末尾の / ・2 階層以上のものだけを参照とみなす
                if not (re.search(r"\.[A-Za-z0-9]+$", target) or target.endswith("/") or target.count("/") >= 2):
                    continue
                if target.startswith(GENERATED_PREFIXES) or rel.startswith(".github/") and target.startswith("artifacts/"):
                    continue
                if target not in tracked and target.rstrip("/") not in dirs:
                    report(rel, lineno, "path", target, "not a tracked file or directory")
            for m in ROOT_FILE_REF.finditer(line):
                if m.group(1) not in tracked and not rel.endswith(".py"):
                    report(rel, lineno, "file", m.group(1), "not a tracked root file")
            for m in SWIFT_FILE_REF.finditer(line):
                if m.group(1) not in basenames:
                    report(rel, lineno, "swift-file", m.group(1), "no tracked file with this name")
            if targets:
                for m in MAKE_REF.finditer(line):
                    if m.group(1) not in targets:
                        report(rel, lineno, "make-target", m.group(1), "no such target in Makefile")
            for m in LABEL_REF.finditer(comment_part(rel, line)):
                if m.group(0) not in labels:
                    report(rel, lineno, "label", m.group(0),
                           "no docs/ heading defines this label; state the rule itself instead")
    return problems


def main(argv):
    root = Path(argv[1]) if len(argv) > 1 else Path(__file__).resolve().parent.parent
    problems = check(root)
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        print(f"REFERENCES_CHECK: FAILED ({len(problems)})", file=sys.stderr)
        return 1
    print("REFERENCES_CHECK: SUCCESS")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
