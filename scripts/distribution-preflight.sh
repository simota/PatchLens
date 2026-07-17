#!/bin/sh
set -eu

case ${1:-} in
  signing)
    if [ -z "${DEVELOPMENT_TEAM:-}" ]; then
      echo "ERROR: set DEVELOPMENT_TEAM to the 10-character Apple Developer Team ID" >&2
      exit 1
    fi
    case "$DEVELOPMENT_TEAM" in
      ??????????) ;; *) echo "ERROR: DEVELOPMENT_TEAM must be a 10-character Team ID" >&2; exit 1 ;;
    esac
    case "$DEVELOPMENT_TEAM" in
      *[!A-Z0-9]*) echo "ERROR: DEVELOPMENT_TEAM must contain only A-Z and 0-9" >&2; exit 1 ;;
    esac
    identity=${CODE_SIGN_IDENTITY:-}
    [ -n "$identity" ] || { echo "ERROR: set CODE_SIGN_IDENTITY to a Developer ID Application identity" >&2; exit 1; }
    security find-identity -v -p codesigning 2>/dev/null \
      | grep -F "\"$identity" \
      | grep -F "($DEVELOPMENT_TEAM)" >/dev/null || {
        echo "ERROR: no Developer ID Application identity for team $DEVELOPMENT_TEAM was found in the keychain" >&2
        echo "Install the certificate/private key, then rerun make distribution-preflight DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM" >&2
        exit 1
      }
    echo "Developer ID signing prerequisites: available ($identity, team $DEVELOPMENT_TEAM)"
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
