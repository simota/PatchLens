#!/usr/bin/env python3
"""リポジトリのビルド設定・entitlements・追跡禁止物・見本整合性・相対リンクを静的に検査する。"""

import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys

REQUIRED_PROJECT_SETTINGS = {
    "deploymentTarget.macOS": "14.0",
    "SWIFT_VERSION": "5.0",
    "ENABLE_HARDENED_RUNTIME": "YES",
}

EXPECTED_ENTITLEMENTS = {
    "com.apple.security.app-sandbox": True,
    "com.apple.security.files.user-selected.read-write": True,
}

REQUIRED_GITIGNORE_ENTRIES = (
    "*.xcodeproj",
    "build/",
    "DerivedData/",
    ".build/",
    "__pycache__/",
    "*.pyc",
)

FORBIDDEN_TRACKED_PATTERNS = (
    re.compile(r"(?:^|/)[^/]+\.xcodeproj(?:/|$)"),
    re.compile(r"(?:^|/)build/"),
    re.compile(r"(?:^|/)DerivedData/"),
    re.compile(r"(?:^|/)__pycache__/"),
    re.compile(r"\.pyc$"),
    re.compile(r"(?:^|/)\.DS_Store$"),
)

ROOT_MARKDOWN_CANDIDATES = ("README.md", "AGENTS.md", "CLAUDE.md", "CONTRIBUTING.md")
MARKDOWN_LINK = re.compile(r"\[[^\]]*\]\(([^)\n]+)\)")
INLINE_CODE = re.compile(r"`[^`\n]+`")


def _strip_yaml_comment(value):
    in_quote = None
    for index, ch in enumerate(value):
        if in_quote:
            if ch == in_quote:
                in_quote = None
        elif ch in ("'", '"'):
            in_quote = ch
        elif ch == "#" and (index == 0 or value[index - 1].isspace()):
            return value[:index].strip()
    return value.strip()


def _unquote_yaml_scalar(value):
    cleaned = _strip_yaml_comment(value)
    if len(cleaned) >= 2 and cleaned[0] == cleaned[-1] and cleaned[0] in ("'", '"'):
        return cleaned[1:-1]
    return cleaned


def _parse_yaml_bool(value):
    scalar = _unquote_yaml_scalar(value).lower()
    if scalar == "true":
        return True
    if scalar == "false":
        return False
    return _unquote_yaml_scalar(value)


def parse_project_yml_contract(text):
    """project.yml から検証対象の設定と PatchLens.entitlements.properties を抽出する。"""
    lines = text.splitlines()
    deployment_macos = None
    swift_version = None
    hardened_runtime = None
    entitlements = {}

    in_options = False
    in_deployment_target = False
    in_root_settings_base = False
    in_patchlens_target = False
    in_patchlens_settings_base = False
    in_entitlements = False
    in_entitlements_props = False

    for line in lines:
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue

        if not line.startswith(" "):
            in_options = stripped == "options:"
            in_deployment_target = False
            in_root_settings_base = False
            in_patchlens_target = False
            in_patchlens_settings_base = False
            in_entitlements = False
            in_entitlements_props = False
            continue

        indent = len(line) - len(line.lstrip(" "))

        if in_options:
            if indent == 2:
                in_deployment_target = stripped == "deploymentTarget:"
            elif in_deployment_target and indent == 4 and stripped.startswith("macOS:"):
                deployment_macos = _unquote_yaml_scalar(stripped.split(":", 1)[1])

        if indent == 2 and stripped == "base:":
            in_root_settings_base = True
        elif indent <= 2 and in_root_settings_base:
            in_root_settings_base = False
        elif in_root_settings_base and indent == 4 and stripped.startswith("SWIFT_VERSION:"):
            swift_version = _unquote_yaml_scalar(stripped.split(":", 1)[1])

        if indent == 2 and stripped.endswith(":"):
            in_patchlens_target = stripped == "PatchLens:"
            in_patchlens_settings_base = False
            in_entitlements = False
            in_entitlements_props = False
            continue

        if in_patchlens_target:
            if indent == 4:
                in_entitlements = stripped == "entitlements:"
                in_entitlements_props = False
                in_patchlens_settings_base = False
                if stripped == "settings:":
                    in_patchlens_settings_base = False
            elif indent == 6:
                if in_entitlements:
                    in_entitlements_props = stripped == "properties:"
                else:
                    in_patchlens_settings_base = stripped == "base:"
            elif indent == 8:
                if in_patchlens_settings_base and stripped.startswith("ENABLE_HARDENED_RUNTIME:"):
                    hardened_runtime = _unquote_yaml_scalar(stripped.split(":", 1)[1])
                elif in_entitlements_props and ":" in stripped:
                    key, raw_value = stripped.split(":", 1)
                    entitlements[_unquote_yaml_scalar(key)] = _parse_yaml_bool(raw_value)

    return {
        "deploymentTarget.macOS": deployment_macos,
        "SWIFT_VERSION": swift_version,
        "ENABLE_HARDENED_RUNTIME": hardened_runtime,
        "entitlements": entitlements,
    }


def check_project_yml_and_entitlements(root):
    problems = []
    project_yml = root / "project.yml"
    if not project_yml.is_file():
        return ["contract(a): project.yml is missing"]

    parsed = parse_project_yml_contract(project_yml.read_text(encoding="utf-8"))
    for key, expected in REQUIRED_PROJECT_SETTINGS.items():
        actual = parsed.get(key)
        if actual != expected:
            problems.append(
                f"contract(a): project.yml {key} is {actual!r}, expected {expected!r}"
            )

    yml_entitlements = parsed.get("entitlements", {})
    entitlements_path = root / "PatchLens/PatchLens.entitlements"
    if not entitlements_path.is_file():
        problems.append("contract(b): PatchLens/PatchLens.entitlements is missing")
        return problems

    try:
        with entitlements_path.open("rb") as handle:
            plist_entitlements = plistlib.load(handle)
    except Exception as error:
        problems.append(f"contract(b): failed to parse PatchLens.entitlements: {error}")
        return problems

    if yml_entitlements != plist_entitlements:
        problems.append(
            f"contract(b): project.yml entitlements {yml_entitlements!r} differ from "
            f"PatchLens.entitlements {plist_entitlements!r}"
        )
    if yml_entitlements != EXPECTED_ENTITLEMENTS:
        problems.append(
            f"contract(b): project.yml entitlements {yml_entitlements!r} do not match "
            f"least-privilege contract {EXPECTED_ENTITLEMENTS!r}"
        )
    if plist_entitlements != EXPECTED_ENTITLEMENTS:
        problems.append(
            f"contract(b): PatchLens.entitlements {plist_entitlements!r} do not match "
            f"least-privilege contract {EXPECTED_ENTITLEMENTS!r}"
        )
    return problems


def list_tracked_files(root):
    """git リポジトリ内であれば追跡中ファイル一覧を返す。そうでなければ None。"""
    probe = subprocess.run(
        ["git", "-C", str(root), "rev-parse", "--is-inside-work-tree"],
        capture_output=True,
        text=True,
    )
    if probe.returncode != 0 or probe.stdout.strip() != "true":
        return None
    result = subprocess.run(
        ["git", "-C", str(root), "ls-files", "-z"],
        capture_output=True,
    )
    if result.returncode != 0:
        return None
    raw = result.stdout.decode("utf-8", errors="surrogateescape")
    return [entry for entry in raw.split("\0") if entry]


def check_gitignore_and_tracked_files(root, tracked_files=None):
    problems = []
    gitignore = root / ".gitignore"
    if not gitignore.is_file():
        problems.append("contract(c): .gitignore is missing")
    else:
        entries = {
            line.strip()
            for line in gitignore.read_text(encoding="utf-8").splitlines()
            if line.strip() and not line.strip().startswith("#")
        }
        for required in REQUIRED_GITIGNORE_ENTRIES:
            if required not in entries:
                problems.append(f"contract(c): .gitignore is missing required entry {required!r}")

    files = list_tracked_files(root) if tracked_files is None else list(tracked_files)
    if files is not None:
        for path in sorted(files):
            if any(pattern.search(path) for pattern in FORBIDDEN_TRACKED_PATTERNS):
                problems.append(f"contract(c): forbidden artifact is tracked in git: {path}")
    return problems


def _normalize_annotation(item, rect_key):
    return {
        "id": item.get("id"),
        "type": item.get("type"),
        "priority": item.get("priority"),
        "instruction": item.get("instruction"),
        "doNotChange": bool(item.get("doNotChange", False)),
        "targetRect": item.get(rect_key),
    }


def check_site_sample_parity(root):
    problems = []
    site_path = root / "site/first-contract/annotations.json"
    sample_path = root / "samples/FirstContract.patchlens/project.json"
    if not site_path.is_file():
        return ["contract(d): site/first-contract/annotations.json is missing"]
    if not sample_path.is_file():
        return ["contract(d): samples/FirstContract.patchlens/project.json is missing"]

    try:
        site_data = json.loads(site_path.read_text(encoding="utf-8"))
        sample_data = json.loads(sample_path.read_text(encoding="utf-8"))
    except ValueError as error:
        return [f"contract(d): invalid JSON while checking site/sample parity: {error}"]

    for field in ("schemaVersion", "mode", "goal", "screenName"):
        if site_data.get(field) != sample_data.get(field):
            problems.append(
                f"contract(d): site/first-contract/annotations.json {field}={site_data.get(field)!r} "
                f"differs from samples/FirstContract.patchlens/project.json {field}={sample_data.get(field)!r}"
            )

    confirmed_sample = [
        _normalize_annotation(item, "targetRect")
        for item in sample_data.get("annotations", [])
        if item.get("status", "confirmed") == "confirmed"
    ]
    site_annotations = [
        _normalize_annotation(item, "rect" if "rect" in item else "targetRect")
        for item in site_data.get("annotations", [])
    ]
    if site_annotations != confirmed_sample:
        problems.append(
            "contract(d): site/first-contract/annotations.json confirmed annotations differ "
            "from samples/FirstContract.patchlens/project.json"
        )
    return problems


def _markdown_files(root, tracked_files=None):
    if tracked_files is not None:
        selected = []
        for rel in sorted(tracked_files):
            path = root / rel
            if not path.is_file():
                continue
            if (
                rel in ROOT_MARKDOWN_CANDIDATES
                or (rel.startswith("docs/") and rel.endswith(".md"))
                or (rel.startswith("samples/") and "/" not in rel[len("samples/"):] and rel.endswith(".md"))
            ):
                selected.append(path)
        return selected

    files = []
    for name in ROOT_MARKDOWN_CANDIDATES:
        candidate = root / name
        if candidate.is_file():
            files.append(candidate)
    docs_dir = root / "docs"
    if docs_dir.is_dir():
        files.extend(sorted(docs_dir.rglob("*.md")))
    samples_dir = root / "samples"
    if samples_dir.is_dir():
        files.extend(sorted(samples_dir.glob("*.md")))
    return files


def _extract_link_target(raw_target):
    target = raw_target.strip()
    if target.startswith("<") and ">" in target:
        target = target[1:target.index(">")].strip()
    else:
        target = target.split()[0] if target else ""
    if not target or target.startswith(("http://", "https://", "mailto:", "#")):
        return None
    path_only = target.split("#", 1)[0].split("?", 1)[0].strip()
    return path_only or None


def check_relative_markdown_links(root, tracked_files=None):
    problems = []
    resolved_root = root.resolve()
    for md_path in _markdown_files(root, tracked_files=tracked_files):
        rel_md = md_path.relative_to(root).as_posix()
        in_fence = False
        fence_marker = None
        for lineno, line in enumerate(md_path.read_text(encoding="utf-8").splitlines(), 1):
            stripped = line.lstrip()
            if stripped.startswith(("```", "~~~")):
                marker = stripped[:3]
                if not in_fence:
                    in_fence = True
                    fence_marker = marker
                elif marker == fence_marker:
                    in_fence = False
                    fence_marker = None
                continue
            if in_fence:
                continue
            scrubbed = INLINE_CODE.sub("", line)
            for match in MARKDOWN_LINK.finditer(scrubbed):
                target = _extract_link_target(match.group(1))
                if target is None:
                    continue
                resolved = (md_path.parent / target).resolve()
                try:
                    resolved.relative_to(resolved_root)
                    inside_repo = True
                except ValueError:
                    inside_repo = False
                if not inside_repo or not resolved.exists():
                    problems.append(
                        f"contract(e): {rel_md}:{lineno} has broken relative link {target!r}"
                    )
    return problems


def check(root, tracked_files=None):
    root = Path(root)
    problems = []
    problems.extend(check_project_yml_and_entitlements(root))
    problems.extend(check_gitignore_and_tracked_files(root, tracked_files=tracked_files))
    problems.extend(check_site_sample_parity(root))
    problems.extend(check_relative_markdown_links(root, tracked_files=tracked_files))
    return problems


def main(argv):
    root = Path(argv[1]) if len(argv) > 1 else Path(__file__).resolve().parent.parent
    problems = check(root)
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        print(f"REPO_CONTRACTS_CHECK: FAILED ({len(problems)})", file=sys.stderr)
        return 1
    print("REPO_CONTRACTS_CHECK: SUCCESS")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
