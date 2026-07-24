#!/bin/sh
set -eu

case ${1:-} in
  signing)
    resolved=$(security find-identity -v -p codesigning 2>/dev/null |
      "$(dirname "$0")/resolve-signing-identity.sh" pair)
    team=$(printf '%s\n' "$resolved" | cut -f1)
    identity=$(printf '%s\n' "$resolved" | cut -f2-)
    echo "Developer ID signing prerequisites: available ($identity, team $team)"
    ;;
  team|identity)
    security find-identity -v -p codesigning 2>/dev/null |
      "$(dirname "$0")/resolve-signing-identity.sh" "$1"
    ;;
  notarization)
    if [ -z "${NOTARY_PROFILE:-}" ]; then
      echo "ERROR: set NOTARY_PROFILE to an existing notarytool Keychain profile name" >&2
      exit 1
    fi
    security find-generic-password -a "$NOTARY_PROFILE" >/dev/null 2>&1 || {
      echo "ERROR: Keychain credentials for NOTARY_PROFILE=$NOTARY_PROFILE were not found" >&2
      echo "Create them explicitly with xcrun notarytool store-credentials, then rerun this preflight" >&2
      exit 1
    }
    echo "Notarization credentials: available (no submission performed)"
    ;;
  *) echo "usage: $0 signing|notarization" >&2; exit 2 ;;
esac
