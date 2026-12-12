#!/bin/bash
set -euo pipefail

apple_settings=(SIGN_ID NOTARY_KEY_ID NOTARY_ISSUER_ID DEVELOPER_ID_P12_BASE64 P12_PASSWORD APP_PROFILE_BASE64 FILTER_PROFILE_BASE64 NOTARY_KEY_BASE64)
configured=0
for name in "${apple_settings[@]}"; do
  if [[ -n "${!name:-}" ]]; then configured=$((configured + 1)); fi
done
if [[ $configured == 0 ]]; then
  mode=adhoc
elif [[ $configured == ${#apple_settings[@]} ]]; then
  mode=notarized
else
  echo "Incomplete Apple signing configuration. Configure all eight settings or leave all unset." >&2
  exit 1
fi
if [[ "${1:-}" == --check-mode ]]; then echo "$mode"; exit 0; fi

[[ "${GITHUB_ACTIONS:-}" == true && "${RELEASE_TAG:-}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
case "${GITHUB_EVENT_NAME:-}" in
  push) [[ "$GITHUB_REF" == "refs/tags/$RELEASE_TAG" ]] || exit 1 ;;
  workflow_dispatch) [[ "$GITHUB_REF" == refs/heads/main && "$mode" == adhoc ]] || exit 1 ;;
  *) exit 1 ;;
esac
: "${RUNNER_TEMP:?}" "${GITHUB_RUN_NUMBER:?}" "${GITHUB_OUTPUT:?}"
export -n DEVELOPER_ID_P12_BASE64 P12_PASSWORD APP_PROFILE_BASE64 FILTER_PROFILE_BASE64 NOTARY_KEY_BASE64

work=$(mktemp -d "$RUNNER_TEMP/whereabouts.XXXXXXXX")
keychain="$work/release.keychain-db"
original=()
cleanup() {
  if [[ ${#original[@]} -gt 0 ]]; then security list-keychains -d user -s "${original[@]}" || true; fi
  if [[ -f "$keychain" ]]; then security delete-keychain "$keychain" >/dev/null 2>&1 || true; fi
  rm -rf "$work"
}
trap cleanup EXIT

setup_signing() {
  umask 077
  while IFS= read -r path; do original+=("$path"); done < <(security list-keychains -d user | sed -E 's/^[[:space:]]*"//; s/"[[:space:]]*$//')
  export APP_PROFILE="$work/app.provisionprofile" FILTER_PROFILE="$work/filter.provisionprofile"
  printf '%s' "$DEVELOPER_ID_P12_BASE64" | base64 -D > "$work/signing.p12"
  printf '%s' "$APP_PROFILE_BASE64" | base64 -D > "$APP_PROFILE"
  printf '%s' "$FILTER_PROFILE_BASE64" | base64 -D > "$FILTER_PROFILE"
  password=$(openssl rand -hex 32)
  security create-keychain -p "$password" "$keychain"
  security set-keychain-settings -lut 10800 "$keychain"
  security unlock-keychain -p "$password" "$keychain"
  security import "$work/signing.p12" -P "$P12_PASSWORD" -T /usr/bin/codesign -k "$keychain"
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
  security list-keychains -d user -s "$keychain"
  unset DEVELOPER_ID_P12_BASE64 P12_PASSWORD APP_PROFILE_BASE64 FILTER_PROFILE_BASE64 password
  umask 022
}

notarize() {
  local upload="$1" target="$2"
  if ! xcrun notarytool submit "$upload" --key "$work/AuthKey.p8" --key-id "$NOTARY_KEY_ID" \
      --issuer "$NOTARY_ISSUER_ID" --wait --output-format plist > "$work/notary.plist"; then
    plutil -extract id raw -o - "$work/notary.plist" || true
    return 1
  fi
  plutil -p "$work/notary.plist"
  [[ "$(plutil -extract status raw -o - "$work/notary.plist")" == Accepted ]] || return 1
  xcrun stapler staple "$target"
  xcrun stapler validate "$target"
}

version="${RELEASE_TAG#v}"
app=build/Whereabouts.app
echo "Packaging $RELEASE_TAG ($mode)"
plutil -replace CFBundleShortVersionString -string "$version" Resources/Info.plist
plutil -replace CFBundleVersion -string "$GITHUB_RUN_NUMBER" Resources/Info.plist
if [[ "$mode" == notarized ]]; then
  setup_signing
  ./build.sh standalone
else
  SIGN_ID=- APP_PROFILE= FILTER_PROFILE= ./build.sh
  codesign -dv "$app" 2>&1 | grep -Fx 'Signature=adhoc'
fi
[[ "$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")" == "$version" ]]
./Scripts/check.sh --selftest
if [[ "$mode" == notarized ]]; then
  ./Scripts/check.sh --update-selftest --require-signed
else
  ./Scripts/check.sh --update-selftest
fi
python3 Scripts/test_measure_runtime.py
node Scripts/test-alibi-tabs.mjs

if [[ "$mode" == notarized ]]; then
  (umask 077; printf '%s' "$NOTARY_KEY_BASE64" | base64 -D > "$work/AuthKey.p8")
  unset NOTARY_KEY_BASE64
  ditto -c -k --keepParent "$app" "$work/app.zip"
  notarize "$work/app.zip" "$app"
fi
codesign --verify --deep --strict "$app"
mkdir "$work/image" build/distribution
ditto "$app" "$work/image/Whereabouts.app"
ln -s /Applications "$work/image/Applications"
image="Whereabouts-$version.dmg"
cd build/distribution
for attempt in 1 2 3; do
  if hdiutil create -ov -volname Whereabouts -srcfolder "$work/image" -format UDZO "$image"; then break; fi
  if [[ $attempt == 3 ]]; then exit 1; fi
  sleep 5
done
if [[ "$mode" == notarized ]]; then
  codesign --timestamp --sign "$SIGN_ID" "$image"
  notarize "$image" "$image"
  codesign --verify --strict "$image"
fi
hdiutil verify "$image"
shasum -a 256 "$image" > "$image.sha256"
echo "mode=$mode" >> "$GITHUB_OUTPUT"
