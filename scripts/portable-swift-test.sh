#!/bin/bash
# Run the platform-independent part of the PatchLens XCTest suite with a Linux (or any non-Xcode) Swift toolchain.
#
# The app is macOS-only, but models, renderers (Markdown / JSON / human summary / manifest), persistence and
# several services only need Foundation. This script copies every app source that does not import AppKit /
# SwiftUI / ImageIO / Vision etc. into a temporary SwiftPM package, adds harness-only CoreGraphics stand-ins
# (scripts/portable_swift/LinuxCGShim.swift), drops files that still do not compile, and runs the tests that
# compile against what remains. It is a supplement to `make test` on macOS, never a replacement:
# canvas, views, view models, image decoding and Vision are not covered.
#
# Usage: scripts/portable-swift-test.sh            (uses `swift` from PATH)
#        SWIFT_BIN=/path/to/usr/bin scripts/portable-swift-test.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ -n "${SWIFT_BIN:-}" ]; then export PATH="$SWIFT_BIN:$PATH"; fi
command -v swift >/dev/null || { echo "swift not found (set SWIFT_BIN)" >&2; exit 2; }
WORK="${PORTABLE_SWIFT_WORK:-${TMPDIR:-/tmp}/patchlens-portable-swift}"
rm -rf "$WORK/Sources" "$WORK/Tests"; mkdir -p "$WORK/Sources/PatchLens" "$WORK/Tests/PatchLensTests"
PLATFORM_IMPORTS='^import (AppKit|SwiftUI|ImageIO|UniformTypeIdentifiers|CoreImage|CoreText|Combine|Vision)'

while IFS= read -r -d '' file; do
  grep -qE "$PLATFORM_IMPORTS" "$file" && continue
  sed -e 's/^import CoreGraphics$/import Foundation/' -e 's/^import os$/import Foundation/' "$file" \
    > "$WORK/Sources/PatchLens/$(basename "$file")"
done < <(find "$ROOT/PatchLens" -name '*.swift' -print0)
cp "$ROOT/scripts/portable_swift/LinuxCGShim.swift" "$WORK/Sources/PatchLens/"

cd "$WORK/Sources/PatchLens"
for _ in $(seq 1 100); do
  errs=$(swiftc -typecheck -swift-version 5 ./*.swift 2>&1 | grep -oE '^[^ :]+\.swift:[0-9]+:[0-9]+: error' \
    | cut -d: -f1 | sort -u | grep -v LinuxCGShim || true)
  [ -z "$errs" ] && break
  echo "not portable: $(echo "$errs" | xargs -n1 basename | tr '\n' ' ')" >&2
  rm $errs
done

while IFS= read -r -d '' file; do
  grep -qE "$PLATFORM_IMPORTS" "$file" && continue
  sed -e 's/^import CoreGraphics$/import Foundation/' "$file" > "$WORK/Tests/PatchLensTests/$(basename "$file")"
done < <(find "$ROOT/PatchLensTests" -name '*.swift' -print0)

cat > "$WORK/Package.swift" <<'PKG'
// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "PatchLens", targets: [
  .target(name: "PatchLens", path: "Sources/PatchLens", swiftSettings: [.unsafeFlags(["-enable-testing"])]),
  .testTarget(name: "PatchLensTests", dependencies: ["PatchLens"], path: "Tests/PatchLensTests"),
])
PKG
cd "$WORK"
for _ in $(seq 1 100); do
  errs=$(swift build --build-tests 2>&1 | grep -oE '^/[^ :]+/Tests/PatchLensTests/[^ :]+\.swift:[0-9]+:[0-9]+: error' \
    | cut -d: -f1 | sort -u || true)
  [ -z "$errs" ] && break
  echo "test not portable: $(echo "$errs" | xargs -n1 basename | tr '\n' ' ')" >&2
  rm $errs
done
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
