#!/bin/bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
fail() { echo "ERROR: $*" >&2; exit 1; }
project_version() { sed -nE 's/^ *MARKETING_VERSION: "([^"]+)".*/\1/p' "$root/project.yml"; }

check_tag() {
  local version
  version=$(project_version)
  [ "$1" = "v$version" ] || fail "tag $1 does not match MARKETING_VERSION $version in project.yml"
  git -C "$root" merge-base --is-ancestor HEAD "$2" || fail "the tagged commit is not on $2"
  echo "Release tag: $1 (on $2)"
}

package() {
  local app=$1 output=$2 version submission result status id archive
  : "${NOTARY_KEY_PATH:?path of the App Store Connect API key}"
  : "${NOTARY_KEY_ID:?App Store Connect key ID}"
  : "${NOTARY_ISSUER_ID:?App Store Connect issuer ID}"
  local credentials=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")

  version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
  [ "$version" = "$(project_version)" ] || fail "the app is version $version, project.yml says $(project_version)"

  rm -rf "$output"
  mkdir -p "$output"
  submission=$(mktemp -d "${TMPDIR:-/tmp}/patchlens-notary.XXXXXX")
  trap "rm -rf '$submission'" EXIT
  ditto -c -k --keepParent "$app" "$submission/PatchLens.zip"
  result=$(xcrun notarytool submit "$submission/PatchLens.zip" "${credentials[@]}" --wait --timeout 30m --output-format json)
  status=$(plutil -extract status raw - <<<"$result")
  id=$(plutil -extract id raw - <<<"$result")
  if [ "$status" != Accepted ]; then
    xcrun notarytool log "$id" "${credentials[@]}" >&2 || true
    fail "notarization $id finished as $status"
  fi

  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
  spctl --assess --type execute --verbose=2 "$app"

  archive="PatchLens-$version.zip"
  ditto -c -k --keepParent "$app" "$output/$archive"
  (cd "$output" && shasum -a 256 "$archive" > "$archive.sha256")
  echo "Release files: $output/$archive, $output/$archive.sha256"
}

case "${1:-}:$#" in
  check-tag:3) check_tag "$2" "$3" ;;
  package:3) package "$2" "$3" ;;
  *) echo "usage: $0 check-tag TAG BRANCH | package APP OUTPUT_DIR" >&2; exit 2 ;;
esac
