#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mode() { env -i "$@" /bin/bash Scripts/release.sh --check-mode; }
keys=(SIGN_ID NOTARY_KEY_ID NOTARY_ISSUER_ID DEVELOPER_ID_P12_BASE64 P12_PASSWORD APP_PROFILE_BASE64 FILTER_PROFILE_BASE64 NOTARY_KEY_BASE64)
values=()
for key in "${keys[@]}"; do values+=("$key=fixture"); done

[[ "$(mode)" == adhoc ]]
[[ "$(mode "${keys[@]/%/=}")" == adhoc ]]
[[ "$(mode "${values[@]}")" == notarized ]]
for key in "${keys[@]}"; do
  if mode "$key=fixture" >/dev/null 2>&1 || mode "${values[@]}" "$key=" >/dev/null 2>&1; then
    echo "Partial configuration accepted for $key" >&2
    exit 1
  fi
done
echo "Release mode checks passed."
