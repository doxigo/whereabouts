#!/bin/bash
# Builds Whereabouts.app with SwiftPM (Command Line Tools are enough, no Xcode).
#   ./build.sh            → build/Whereabouts.app
#   ./build.sh install    → also copies it to /Applications and launches it
#   ./build.sh standalone → requires Developer ID and both app-filter profiles
set -euo pipefail
cd "$(dirname "$0")"

# A stable signing identity keeps macOS permission grants (Automation,
# notifications) across rebuilds; ad-hoc signatures change on every build.
SIGN_ID="${SIGN_ID:-CopperCast Dev}"
if [[ "${1:-}" == standalone || -n "${APP_PROFILE:-}${FILTER_PROFILE:-}" || "$SIGN_ID" == "Developer ID Application: "* ]]; then
  [[ "$SIGN_ID" == "Developer ID Application: "* ]] || { echo "Set SIGN_ID to your Developer ID Application identity." >&2; exit 1; }
  [[ -f "${APP_PROFILE:-}" && -f "${FILTER_PROFILE:-}" ]] || { echo "Set APP_PROFILE and FILTER_PROFILE to the host and network filter provisioning profiles." >&2; exit 1; }
fi
if ! security find-identity -v -p codesigning | grep -F "\"$SIGN_ID\"" >/dev/null; then
  [[ -z "${APP_PROFILE:-}" ]] || { echo "Developer ID Application identity missing from Keychain: $SIGN_ID" >&2; exit 1; }
  SIGN_ID="-"
fi

# The macOS 27 SDK makes @State a macro whose plugin only ships with full Xcode;
# the 26.5 SDK in Command Line Tools still has the property wrapper. With Xcode
# selected (CI), its own SDK has the plugin, so leave the choice to it.
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
link=()
if [ "$(xcode-select -p)" = /Library/Developer/CommandLineTools ] && [ -d "$SDK" ]; then
  export SDKROOT="$SDK"
  # These tools stamp the app as built with the oldest macOS it runs on, and macOS then draws it in its old look.
  link=(-Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker 26.5)
fi

swift build -c release --arch arm64 ${link[@]+"${link[@]}"}
mkdir -p build
stage=$(mktemp -d build/.whereabouts.XXXXXX)
trap 'rm -rf "$stage"' EXIT
APP="$stage/Whereabouts.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Whereabouts "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
# The newest release tag, so the updater doesn't swap a local build for that release, even when
# this checkout is behind it (git describe would name an older tag).
tag=$(git tag --list 'v*' --sort=-v:refname 2>/dev/null | head -1)
if [[ -n "$tag" && "${1:-}" != standalone ]]; then
  plutil -replace CFBundleShortVersionString -string "${tag#v}" "$APP/Contents/Info.plist"
fi
cp Resources/AppIcon.icns Resources/Countries.json "$APP/Contents/Resources/"
python3 Scripts/sign-app-filter.py "$APP" "$SIGN_ID" "${APP_PROFILE:-}" "${FILTER_PROFILE:-}"
rm -rf build/Whereabouts.app
mv "$APP" build/Whereabouts.app
APP=build/Whereabouts.app
echo "Built $APP (signed: $SIGN_ID)"

if [ "${1:-}" = "install" ]; then
  pkill -x Whereabouts 2>/dev/null && sleep 1 || true
  rm -rf /Applications/Whereabouts.app
  cp -R "$APP" /Applications/
  open /Applications/Whereabouts.app
  echo "Installed to /Applications"
fi
