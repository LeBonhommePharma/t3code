#!/bin/bash
# A stand-in for another build of the fork: a given one with the new name and another version.
# Usage: make-build.sh <LP build zip> <version> <new zip>
set -euo pipefail
dir="$(mktemp -d "$RUNNER_TEMP/make.XXXXXX")"
app="$dir/T3 Code (Beta).app"
ditto -x -k "$1" "$dir"
[[ -d "$app" ]] || mv "$dir/T3 Code (LP unofficial).app" "$app"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $2" "$app/Contents/Info.plist"
codesign --force --sign - --preserve-metadata=entitlements,flags "$app"
codesign --verify --deep --strict "$app"
ditto -c -k --sequesterRsrc --keepParent "$app" "$3"
shasum -a 256 "$3"
