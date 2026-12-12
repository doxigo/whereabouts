#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
if [[ "$(xcode-select -p)" == /Library/Developer/CommandLineTools && -d "$SDK" ]]; then export SDKROOT="$SDK"; fi
export WHEREABOUTS_CHECKS=1
swift build --product WhereaboutsChecks --arch arm64
# Exercise real audit-token attribution from a disposable app with a distinct bundle ID.
work=$(mktemp -d "${TMPDIR:-/tmp}/whereabouts-checks.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
contents="$work/WhereaboutsChecks.app/Contents"
mkdir -p "$contents/MacOS"
cp .build/debug/WhereaboutsChecks "$contents/MacOS/"
plutil -create xml1 "$contents/Info.plist"
plutil -insert CFBundleIdentifier -string com.doxigo.WhereaboutsChecks "$contents/Info.plist"
plutil -insert CFBundleExecutable -string WhereaboutsChecks "$contents/Info.plist"
plutil -insert CFBundlePackageType -string APPL "$contents/Info.plist"
"$contents/MacOS/WhereaboutsChecks" "$@"
