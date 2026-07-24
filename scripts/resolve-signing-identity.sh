#!/bin/sh
set -eu

mode=${1:-pair}
team=${DEVELOPMENT_TEAM:-}
identity_filter=${CODE_SIGN_IDENTITY:-Developer ID Application}

if [ -n "$team" ]; then
  case "$team" in
    ??????????) ;;
    *) echo "ERROR: DEVELOPMENT_TEAM must be a 10-character Team ID" >&2; exit 1 ;;
  esac
  case "$team" in
    *[!A-Z0-9]*) echo "ERROR: DEVELOPMENT_TEAM must contain only A-Z and 0-9" >&2; exit 1 ;;
  esac
fi

candidate_file=$(mktemp "${TMPDIR:-/tmp}/patchlens-signing.XXXXXX")
trap 'rm -f "$candidate_file"' EXIT HUP INT TERM

sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' |
  while IFS= read -r candidate; do
    [ -n "$candidate" ] || continue

    if [ "$identity_filter" != "Developer ID Application" ] && [ "$candidate" != "$identity_filter" ]; then
      continue
    fi

    candidate_team=$(printf '%s\n' "$candidate" | sed -n 's/.*(\([A-Z0-9][A-Z0-9]*\))$/\1/p')
    case "$candidate_team" in
      ??????????) ;;
      *) continue ;;
    esac
    case "$candidate_team" in
      *[!A-Z0-9]*) continue ;;
    esac

    if [ -n "$team" ] && [ "$candidate_team" != "$team" ]; then
      continue
    fi

    printf '%s\t%s\n' "$candidate_team" "$candidate" >> "$candidate_file"
  done

count=$(wc -l < "$candidate_file" | tr -d ' ')
case "$count" in
  0)
    echo "ERROR: no usable Developer ID Application identity was found in the keychain" >&2
    echo "Install the certificate and its private key, then rerun make distribution-preflight" >&2
    exit 1
    ;;
  1) ;;
  *)
    echo "ERROR: multiple Developer ID Application identities matched" >&2
    echo "Set DEVELOPMENT_TEAM to select one of these teams:" >&2
    cut -f1 "$candidate_file" | sort -u | sed 's/^/  /' >&2
    exit 1
    ;;
esac

resolved_team=$(cut -f1 "$candidate_file")
resolved_identity=$(cut -f2- "$candidate_file")

case "$mode" in
  pair) printf '%s\t%s\n' "$resolved_team" "$resolved_identity" ;;
  team) printf '%s\n' "$resolved_team" ;;
  identity) printf '%s\n' "$resolved_identity" ;;
  *) echo "usage: $0 [pair|team|identity]" >&2; exit 2 ;;
esac
