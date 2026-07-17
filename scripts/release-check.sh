#!/bin/sh
set -eu

app=${1:-build/PatchLens.xcarchive/Products/Applications/PatchLens.app}
mode=${2:-local}
info="$app/Contents/Info.plist"

[ -d "$app" ] || { echo "ERROR: app bundle not found: $app" >&2; exit 1; }
[ -f "$info" ] || { echo "ERROR: Info.plist not found: $info" >&2; exit 1; }
executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$info")
identifier=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info")
[ -x "$app/Contents/MacOS/$executable" ] || { echo "ERROR: executable missing: $executable" >&2; exit 1; }
[ "$identifier" = "com.patchlens.PatchLens" ] || { echo "ERROR: unexpected bundle ID: $identifier" >&2; exit 1; }

codesign --verify --deep --strict --verbose=2 "$app"
details=$(codesign -dv --verbose=4 "$app" 2>&1)
echo "$details" | grep -q 'flags=.*runtime' || { echo "ERROR: Hardened Runtime is not enabled" >&2; exit 1; }
identity=$(echo "$details" | sed -n 's/^Authority=//p' | head -n 1)
[ -n "$identity" ] || identity="ad-hoc (local validation only)"
echo "Bundle: $identifier"
echo "Signing identity: $identity"

if [ "$mode" = "--distribution" ]; then
  echo "$identity" | grep -q '^Developer ID Application:' || {
    echo "ERROR: public distribution requires a Developer ID Application signature" >&2
    exit 1
  }
  echo "$details" | grep -q '^Timestamp=' || {
    echo "ERROR: public distribution requires a secure signing timestamp" >&2
    exit 1
  }
  if spctl --assess --type execute --verbose=2 "$app"; then
    echo "Gatekeeper: accepted"
  else
    echo "Gatekeeper: not accepted before notarization; verify again after submit + staple"
  fi
else
  echo "Gatekeeper: skipped (not meaningful for an ad-hoc/local archive)"
fi
echo "RELEASE_CHECK: SUCCESS"
