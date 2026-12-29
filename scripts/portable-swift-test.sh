#!/bin/bash
# Run the platform-independent part of the PatchLens XCTest suite with a Linux (or any non-Xcode) Swift toolchain.
#
# The app is macOS-only, but models, renderers (Markdown / JSON / human summary / manifest), persistence and
# several services only need Foundation. This script copies the app sources and tests listed in
# scripts/portable_swift/portable-files.txt into a temporary SwiftPM package with harness-only CoreGraphics
# stand-ins (scripts/portable_swift/LinuxCGShim.swift) and runs the tests. A listed file that no longer
# compiles is a failure, not a silent exclusion. It is a supplement to `make test` on macOS, never a
# replacement: canvas, views, view models, image decoding and Vision are not covered.
#
# PORTABLE_SWIFT_REFRESH=1 rebuilds the list by trial compilation (about 15 minutes) and rewrites it.
#
# Usage: scripts/portable-swift-test.sh            (uses `swift` from PATH)
#        SWIFT_BIN=/path/to/usr/bin scripts/portable-swift-test.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ -n "${SWIFT_BIN:-}" ]; then export PATH="$SWIFT_BIN:$PATH"; fi
command -v swift >/dev/null || { echo "swift not found (set SWIFT_BIN)" >&2; exit 2; }
# One work directory per checkout, locked: concurrent runs from different checkouts must not overwrite
# each other's copied sources, and a second run in the same checkout waits for the first.
WORK="${PORTABLE_SWIFT_WORK:-${TMPDIR:-/tmp}/patchlens-portable-swift-$(printf '%s' "$ROOT" | cksum | cut -d' ' -f1)}"
mkdir -p "$WORK"
if command -v flock >/dev/null; then
  exec 9>"$WORK/.lock"; flock 9
else
  # macOS has no flock(1): mkdir is atomic. A lock left by a process that no longer exists is taken over.
  until mkdir "$WORK/.lockdir" 2>/dev/null; do
    holder="$(cat "$WORK/.lockdir/pid" 2>/dev/null || true)"
    if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then rm -rf "$WORK/.lockdir"; continue; fi
    sleep 1
  done
  echo $$ > "$WORK/.lockdir/pid"
  trap 'rm -rf "$WORK/.lockdir"' EXIT
fi
LIST="$ROOT/scripts/portable_swift/portable-files.txt"
REFRESH="${PORTABLE_SWIFT_REFRESH:-0}"
[ -f "$LIST" ] || REFRESH=1
rm -rf "$WORK/Sources" "$WORK/Tests"; mkdir -p "$WORK/Sources/PatchLens" "$WORK/Tests/PatchLensTests"
PLATFORM_IMPORTS='^import (AppKit|SwiftUI|ImageIO|UniformTypeIdentifiers|CoreImage|CoreText|Combine|Vision)'
GEOMETRY_IMPORT='import Foundation'
if [ "$(uname -s)" = Darwin ]; then
  for type in CGFloat CGPoint CGRect CGSize CGVector; do
    GEOMETRY_IMPORT="$GEOMETRY_IMPORT; import struct CoreGraphics.$type"
  done
  {
    echo '@testable import PatchLens'
    sed -nE 's/^public (final class|enum|struct) (CG[A-Za-z]+).*/typealias \2 = PatchLens.\2/p' "$ROOT/scripts/portable_swift/LinuxCGShim.swift"
  } > "$WORK/Tests/PatchLensTests/ShimTypeSelection.swift"
fi

listed() { [ "$REFRESH" = 1 ] || grep -qxF "$1" "$LIST"; }
unlisted=0
while IFS= read -r -d '' file; do
  grep -qE "$PLATFORM_IMPORTS" "$file" && continue
  rel="${file#"$ROOT"/}"
  if ! listed "$rel"; then unlisted=$((unlisted + 1)); continue; fi
  sed -e "s/^import CoreGraphics\$/$GEOMETRY_IMPORT/" -e 's/^import os$/import Foundation/' "$file" \
    > "$WORK/Sources/PatchLens/$(basename "$file")"
done < <(find "$ROOT/PatchLens" -name '*.swift' -print0 | sort -z)
cp "$ROOT/scripts/portable_swift/LinuxCGShim.swift" "$WORK/Sources/PatchLens/"

while IFS= read -r -d '' file; do
  grep -qE "$PLATFORM_IMPORTS" "$file" && continue
  rel="${file#"$ROOT"/}"
  if ! listed "$rel"; then unlisted=$((unlisted + 1)); continue; fi
  sed -e "s/^import CoreGraphics\$/$GEOMETRY_IMPORT/" "$file" > "$WORK/Tests/PatchLensTests/$(basename "$file")"
done < <(find "$ROOT/PatchLensTests" -name '*.swift' -print0 | sort -z)
if [ "$REFRESH" != 1 ]; then
  while IFS= read -r rel; do
    [ -f "$ROOT/$rel" ] || { echo "portable-files.txt lists a missing file: $rel (run with PORTABLE_SWIFT_REFRESH=1)" >&2; exit 1; }
  done < "$LIST"
fi

cat > "$WORK/Package.swift" <<'PKG'
// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "PatchLens", platforms: [.macOS(.v14)], targets: [
  .target(name: "PatchLens", path: "Sources/PatchLens", swiftSettings: [.unsafeFlags(["-enable-testing"])]),
  .testTarget(name: "PatchLensTests", dependencies: ["PatchLens"], path: "Tests/PatchLensTests"),
])
PKG

if [ "$REFRESH" = 1 ]; then
  # Trial compilation: drop sources, then tests, that do not compile without Apple frameworks.
  cd "$WORK/Sources/PatchLens"
  for _ in $(seq 1 100); do
    errs=$(swiftc -typecheck -swift-version 5 ./*.swift 2>&1 | grep -oE '^[^ :]+\.swift:[0-9]+:[0-9]+: error' \
      | cut -d: -f1 | sort -u | grep -v LinuxCGShim || true)
    [ -z "$errs" ] && break
    echo "not portable: $(echo "$errs" | xargs -n1 basename | tr '\n' ' ')" >&2
    rm $errs
  done
  cd "$WORK"
  for _ in $(seq 1 100); do
    errs=$(swift build --build-tests 2>&1 | grep -oE '^/[^ :]+/Tests/PatchLensTests/[^ :]+\.swift:[0-9]+:[0-9]+: error' \
      | cut -d: -f1 | sort -u || true)
    [ -z "$errs" ] && break
    echo "test not portable: $(echo "$errs" | xargs -n1 basename | tr '\n' ' ')" >&2
    rm $errs
  done
  { for f in Sources/PatchLens/*.swift; do b=$(basename "$f"); [ "$b" = LinuxCGShim.swift ] && continue
      find "$ROOT/PatchLens" -name "$b" | sed "s#^$ROOT/##"; done
    for f in Tests/PatchLensTests/*.swift; do find "$ROOT/PatchLensTests" -name "$(basename "$f")" | sed "s#^$ROOT/##"; done
  } | sort > "$LIST"
  echo "rewrote $LIST ($(wc -l < "$LIST" | tr -d ' ') files)"
else
  cd "$WORK"
  if ! swift build --build-tests > "$WORK/build.log" 2>&1; then
    grep -E '^/[^ ]+: error:' "$WORK/build.log" | sed "s#^$WORK/[A-Za-z]*/[A-Za-z]*/##" | sort -u | head -30 >&2 || true
    echo "a file listed in scripts/portable_swift/portable-files.txt does not compile (full log: $WORK/build.log)." >&2
    echo "Fix the error; if the file now needs an Apple framework, run with PORTABLE_SWIFT_REFRESH=1." >&2
    exit 1
  fi
  [ "$unlisted" -eq 0 ] || echo "note: $unlisted candidate files are not in portable-files.txt and were not compiled (PORTABLE_SWIFT_REFRESH=1 to re-evaluate)" >&2
fi
echo "portable sources: $(ls Sources/PatchLens | wc -l | tr -d ' ')  test files: $(ls Tests/PatchLensTests | wc -l | tr -d ' ')"

# Skipped here, still run by `make test` on macOS:
# - pixel tests that need real CGImage/CGContext (the shim cannot draw);
# - assertions that depend on APFS case-insensitive names, macOS symlink resolution or NSNumber->CGFloat bridging.
swift test \
  --skip AlignmentEstimatorTests --skip ConformanceEngineTests --skip ConformanceGuardrailTests \
  --skip ServicePerformanceBenchmarkTests --skip ProjectStoreFileIdentityTests \
  --skip 'ProjectStoreFailureTests.testHistoryImagesWithReusedIDsKeepDistinctPixelsAndAreEventuallyPruned' \
  --skip 'CorrespondenceRendererTests.testJSONCorrespondenceC1Reference' 2>&1 \
  | tee "$WORK/test.log" | grep -E 'error:|Executed [0-9]+ tests' | tail -20
grep -qE "Executed [0-9]+ tests, with 0 failures" <(grep -E "Executed [0-9]+ tests" "$WORK/test.log" | tail -1)
