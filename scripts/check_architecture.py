#!/usr/bin/env python3
"""レイヤーの依存方向を、ソースの静的検査で確かめる（Xcode 不要）。

docs/spec/10_swiftui_architecture.md の規則のうち、テキストから機械的に判定できるものだけを扱う。

  R1  Models は SwiftUI / AppKit / Combine を import せず、ProjectViewModel を参照しない。
  R2  Services / Persistence は SwiftUI / Combine を import せず、ProjectViewModel を参照しない。
  R3  patchlens verify CLI と共有するソース（project.yml の PatchLensVerifyCLI.sources）は
      SwiftUI / AppKit / Combine を import しない。
  R4  Views / Canvas は Services / Persistence の型を直接呼ばない（生成・static 呼び出し）。
      ProjectViewModel を経由する。値型と純粋な計算は VIEW_SAFE_TYPES で除く。

R4 には既知の違反が残っている（KNOWN_VIEW_CALLS）。件数が一致しないと失敗するため、
増えたときも、解消したのに一覧を直していないときも検出する。

コンパイラの代わりではない。コメントと文字列の除去は行単位の近似で、型名はファイル内の宣言から集める。
"""

from pathlib import Path
import re
import sys

UI_IMPORTS = ("SwiftUI", "AppKit", "Combine")
VIEW_MODEL = "ProjectViewModel"

# Views / Canvas から直接使ってよい Services の型（I/O も状態も持たない値・計算）。
VIEW_SAFE_TYPES = {
    "AgentReportCheck",  # 報告照合の結果（値型）。照合の実行は ProjectViewModel.checkAgentReport を通す。
    "AlignmentResult",
    "AnnotationOrderMove",
    "BadgeCollisionTracker",
    "BadgeLayout",
    "DiffOptions",
    "ExportHandoff",
    "ExportResult",
    "ReadabilityDiagnostics",
}

# R4 の既知の違反: (ファイル, 型) -> 件数。解消したらここから消す。
KNOWN_VIEW_CALLS = {
    ("PatchLens/Views/ToolbarView.swift", "ExportLocationStore"): 3,
    ("PatchLens/Views/ExportHandoffView.swift", "PasteboardImageWriter"): 1,
}

TYPE_DECLARATION = re.compile(
    r"^\s*(?:(?:public|internal|private|fileprivate|final)\s+)*(?:struct|enum|class|actor)\s+([A-Z]\w*)",
    re.MULTILINE,
)
IMPORT = re.compile(r"^\s*import\s+(\w+)", re.MULTILINE)
BLOCK_COMMENT = re.compile(r"/\*.*?\*/", re.DOTALL)
STRING_LITERAL = re.compile(r'"(?:\\.|[^"\\\n])*"')
LINE_COMMENT = re.compile(r"//[^\n]*")


def strip_comments_and_strings(source):
    source = BLOCK_COMMENT.sub("", source)
    source = STRING_LITERAL.sub('""', source)
    return LINE_COMMENT.sub("", source)


def swift_files(root, relative):
    path = root / relative
    if path.is_file():
        return [path]
    return sorted(path.rglob("*.swift"))


def cli_shared_sources(root):
    """project.yml から PatchLensVerifyCLI の sources を読む（YAML ライブラリに依存しない）。"""
    lines = (root / "project.yml").read_text(encoding="utf-8").splitlines()
    paths, in_target, in_sources = [], False, False
    for line in lines:
        if re.match(r"^  PatchLensVerifyCLI:\s*$", line):
            in_target = True
            continue
        if in_target and re.match(r"^  \S", line):
            break
        if not in_target:
            continue
        if re.match(r"^    sources:\s*$", line):
            in_sources = True
            continue
        if in_sources:
            match = re.match(r"^      - path:\s*(\S+)\s*$", line)
            if match:
                paths.append(match.group(1))
            elif re.match(r"^    \S", line):
                in_sources = False
    return [path for path in paths if path != "PatchLensVerifyCLI"]


def check(root):
    """違反の一覧（文字列）を返す。空なら合格。"""
    root = Path(root)
    problems = []

    def relative(path):
        return path.relative_to(root).as_posix()

    def check_imports(files, forbidden, rule):
        for path in files:
            for module in IMPORT.findall(path.read_text(encoding="utf-8")):
                if module in forbidden:
                    problems.append(f"{rule}: {relative(path)} imports {module}")

    def check_view_model_free(files, rule):
        pattern = re.compile(rf"\b{VIEW_MODEL}\b")
        for path in files:
            code = strip_comments_and_strings(path.read_text(encoding="utf-8"))
            if pattern.search(code):
                problems.append(f"{rule}: {relative(path)} references {VIEW_MODEL}")

    models = swift_files(root, "PatchLens/Models")
    lower = swift_files(root, "PatchLens/Services") + swift_files(root, "PatchLens/Persistence")
    check_imports(models, UI_IMPORTS, "R1")
    check_view_model_free(models, "R1")
    check_imports(lower, ("SwiftUI", "Combine"), "R2")
    check_view_model_free(lower, "R2")

    shared = cli_shared_sources(root)
    if not shared:
        problems.append("R3: no PatchLensVerifyCLI sources found in project.yml")
    for entry in shared:
        if not (root / entry).exists():
            problems.append(f"R3: project.yml lists a missing source: {entry}")
            continue
        check_imports(swift_files(root, entry), UI_IMPORTS, "R3")

    lower_types = set()
    for path in lower:
        lower_types.update(TYPE_DECLARATION.findall(strip_comments_and_strings(path.read_text(encoding="utf-8"))))
    guarded = sorted(lower_types - VIEW_SAFE_TYPES)
    found = {}
    if guarded:
        call = re.compile(r"\b(" + "|".join(map(re.escape, guarded)) + r")\b\s*[.(]")
        for path in swift_files(root, "PatchLens/Views") + swift_files(root, "PatchLens/Canvas"):
            code = strip_comments_and_strings(path.read_text(encoding="utf-8"))
            for name in call.findall(code):
                key = (relative(path), name)
                found[key] = found.get(key, 0) + 1
    for key in sorted(set(found) | set(KNOWN_VIEW_CALLS)):
        actual, expected = found.get(key, 0), KNOWN_VIEW_CALLS.get(key, 0)
        if actual > expected:
            problems.append(
                f"R4: {key[0]} calls {key[1]} directly ({actual}, allowed {expected}); go through {VIEW_MODEL}"
            )
        elif actual < expected:
            problems.append(
                f"R4: {key[0]} now calls {key[1]} {actual} time(s), fewer than the {expected} recorded; "
                "update KNOWN_VIEW_CALLS in scripts/check_architecture.py"
            )
    return problems


def main(argv):
    root = Path(argv[1]) if len(argv) > 1 else Path(__file__).resolve().parent.parent
    problems = check(root)
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        print(f"ARCHITECTURE_CHECK: FAILED ({len(problems)})", file=sys.stderr)
        return 1
    known = sum(KNOWN_VIEW_CALLS.values())
    print(f"ARCHITECTURE_CHECK: SUCCESS (known view-to-service calls: {known})")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
