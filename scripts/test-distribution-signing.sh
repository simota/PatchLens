#!/bin/sh
set -eu

# Fixture の選択が、開発者の実際の署名設定に影響されないようにする。
unset DEVELOPMENT_TEAM CODE_SIGN_IDENTITY

resolver="$(dirname "$0")/resolve-signing-identity.sh"
fixture=$(mktemp "${TMPDIR:-/tmp}/patchlens-signing-test.XXXXXX")
trap 'rm -f "$fixture"' EXIT HUP INT TERM

write_single_fixture() {
  printf '%s\n' \
    '  1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Developer ID Application: Example Developer (ABC123DEF4)"' \
    '     1 valid identities found' > "$fixture"
}

write_single_fixture
[ "$("$resolver" team < "$fixture")" = "ABC123DEF4" ]
[ "$("$resolver" identity < "$fixture")" = "Developer ID Application: Example Developer (ABC123DEF4)" ]
[ "$(DEVELOPMENT_TEAM=ABC123DEF4 "$resolver" team < "$fixture")" = "ABC123DEF4" ]

if DEVELOPMENT_TEAM=ZZZ999YYY8 "$resolver" team < "$fixture" >/dev/null 2>&1; then
  echo "ERROR: a non-matching team unexpectedly passed" >&2
  exit 1
fi

printf '%s\n' \
  '  1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Developer ID Application: Example Developer (ABC123DEF4)"' \
  '  2) BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB "Developer ID Application: Other Developer (ZZZ999YYY8)"' \
  '     2 valid identities found' > "$fixture"

if "$resolver" team < "$fixture" >/dev/null 2>&1; then
  echo "ERROR: ambiguous identities unexpectedly passed" >&2
  exit 1
fi
[ "$(DEVELOPMENT_TEAM=ZZZ999YYY8 "$resolver" team < "$fixture")" = "ZZZ999YYY8" ]

printf '%s\n' '     0 valid identities found' > "$fixture"
if "$resolver" team < "$fixture" >/dev/null 2>&1; then
  echo "ERROR: an empty identity list unexpectedly passed" >&2
  exit 1
fi

echo "DISTRIBUTION_SIGNING_TEST: SUCCESS"
