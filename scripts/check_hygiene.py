#!/usr/bin/env python3
"""秘密情報・秘密鍵・個人ローカルパス・見本パッケージの自己完結性を検査する。"""

import json
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys

BINARY_EXTENSIONS = frozenset(
    {
        ".png",
        ".jpg",
        ".jpeg",
        ".gif",
        ".webp",
        ".icns",
        ".ico",
        ".pdf",
        ".zip",
        ".gz",
        ".tar",
        ".woff",
        ".woff2",
        ".ttf",
        ".otf",
        ".mp4",
        ".mov",
        ".xcresult",
    }
)

SKIP_WALK_DIRS = frozenset({".git", ".noa", "build", "DerivedData", "__pycache__", ".build"})

PRIVATE_KEY_PATTERN = re.compile(r"BEGIN (?:RSA |EC |OPENSSH |DSA |PGP )?PRIVATE KEY")
TOKEN_PATTERNS = (
    ("github_classic_token", re.compile(r"ghp_[A-Za-z0-9]{20,}")),
    ("github_oauth_token", re.compile(r"gho_[A-Za-z0-9]{20,}")),
    ("github_fine_grained_token", re.compile(r"github_pat_[A-Za-z0-9_]{20,}")),
    ("aws_access_key", re.compile(r"AKIA[0-9A-Z]{16}")),
    ("api_secret_key", re.compile(r"sk-[A-Za-z0-9]{20,}")),
)
PERSONAL_PATH_PATTERN = re.compile(
    r"(?:/Us" r"ers/[^/\s\"'`]+/|/ho" r"me/[^/\s\"'`]+/|/pri" r"vate/var/)"
)

_SYNTHETIC_RECOVERY_PATH = "/Us" "ers/someone/Checkout.patchlens"
PERSONAL_PATH_EXACT_LINE_ALLOWLIST = frozenset(
    {
        (
            "PatchLensTests/PersistenceTests/RecoveryStoreTests.swift",
            f'store.write(project, originalPath: "{_SYNTHETIC_RECOVERY_PATH}")',
        ),
        (
            "PatchLensTests/PersistenceTests/RecoveryStoreTests.swift",
            f'XCTAssertEqual(info.originalPath, "{_SYNTHETIC_RECOVERY_PATH}")',
        ),
    }
)


def list_scan_files(root, tracked_files=None):
    if tracked_files is not None:
        return sorted(tracked_files)

    probe = subprocess.run(
        ["git", "-C", str(root), "rev-parse", "--is-inside-work-tree"],
        capture_output=True,
        text=True,
    )
    if probe.returncode == 0 and probe.stdout.strip() == "true":
        result = subprocess.run(
            ["git", "-C", str(root), "ls-files", "-z"],
            capture_output=True,
        )
        if result.returncode == 0:
            raw = result.stdout.decode("utf-8", errors="surrogateescape")
            return sorted(entry for entry in raw.split("\0") if entry)

    collected = []
    for path in sorted(root.rglob("*")):
        if not path.is_file():
            continue
        rel_parts = path.relative_to(root).parts
        if any(part in SKIP_WALK_DIRS for part in rel_parts):
            continue
        collected.append(path.relative_to(root).as_posix())
    return collected


def check_text_hygiene(root, tracked_files=None):
    problems = []
    for rel in list_scan_files(root, tracked_files=tracked_files):
        path = root / rel
        if not path.is_file():
            continue
        if path.suffix.lower() in BINARY_EXTENSIONS:
            continue
        raw = path.read_bytes()
        if b"\x00" in raw[:8192]:
            continue
        try:
            text = raw.decode("utf-8")
        except UnicodeDecodeError:
            continue

        for lineno, line in enumerate(text.splitlines(), 1):
            if PRIVATE_KEY_PATTERN.search(line):
                problems.append(f"hygiene(secret): {rel}:{lineno} contains a private key header")
            for label, pattern in TOKEN_PATTERNS:
                if pattern.search(line):
                    problems.append(f"hygiene(secret): {rel}:{lineno} matches {label} pattern")
            if PERSONAL_PATH_PATTERN.search(line):
                if (rel, line.strip()) not in PERSONAL_PATH_EXACT_LINE_ALLOWLIST:
                    problems.append(f"hygiene(path): {rel}:{lineno} contains a personal local path")
    return problems


def _validate_sample_image_path(bundle_dir, rel_project, field_label, image_path):
    problems = []
    if not isinstance(image_path, str) or not image_path:
        return [f"hygiene(sample): {rel_project} {field_label} must be a non-empty string"]
    if image_path.startswith("/") or "\\" in image_path:
        problems.append(
            f"hygiene(sample): {rel_project} {field_label}={image_path!r} must be package-relative under images/"
        )
        return problems
    posix = PurePosixPath(image_path)
    if ".." in posix.parts or not posix.parts or posix.parts[0] != "images" or len(posix.parts) < 2:
        problems.append(
            f"hygiene(sample): {rel_project} {field_label}={image_path!r} must stay under images/ without '..'"
        )
        return problems
    resolved_bundle = bundle_dir.resolve()
    resolved_target = (bundle_dir / image_path).resolve()
    try:
        resolved_target.relative_to(resolved_bundle)
        inside_bundle = True
    except ValueError:
        inside_bundle = False
    if not inside_bundle or not resolved_target.is_file():
        problems.append(
            f"hygiene(sample): {rel_project} {field_label}={image_path!r} does not exist inside {bundle_dir.name}"
        )
    return problems


def check_samples_self_contained(root):
    problems = []
    samples_dir = root / "samples"
    if not samples_dir.is_dir():
        return problems
    for project_json in sorted(samples_dir.glob("*.patchlens/project.json")):
        rel_project = project_json.relative_to(root).as_posix()
        try:
            data = json.loads(project_json.read_text(encoding="utf-8"))
        except ValueError as error:
            problems.append(f"hygiene(sample): {rel_project} is invalid JSON: {error}")
            continue
        bundle_dir = project_json.parent
        images = data.get("images")
        if not isinstance(images, list) or not images:
            problems.append(f"hygiene(sample): {rel_project} has no images")
            continue
        for idx, img in enumerate(images):
            problems.extend(
                _validate_sample_image_path(bundle_dir, rel_project, f"images[{idx}].path", img.get("path"))
            )
        verify_ref = data.get("verifyImageRef")
        if isinstance(verify_ref, dict) and "path" in verify_ref:
            problems.extend(
                _validate_sample_image_path(bundle_dir, rel_project, "verifyImageRef.path", verify_ref.get("path"))
            )
    return problems


def check(root, tracked_files=None):
    root = Path(root)
    return check_text_hygiene(root, tracked_files=tracked_files) + check_samples_self_contained(root)


def main(argv):
    root = Path(argv[1]) if len(argv) > 1 else Path(__file__).resolve().parent.parent
    problems = check(root)
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        print(f"HYGIENE_CHECK: FAILED ({len(problems)})", file=sys.stderr)
        return 1
    print("HYGIENE_CHECK: SUCCESS")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
