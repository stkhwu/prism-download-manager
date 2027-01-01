#!/bin/bash
# Build locally, without replacing Prism or installing the updater.
set -euo pipefail
if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo 'Usage: extension/safari/updater/build.sh path/to/stock/Prism.app [new-output-directory]' >&2
    exit 2
fi
src="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$src/../../.." && pwd)"
export APPLE_SIGNING_IDENTITY="${APPLE_SIGNING_IDENTITY:-Apple Development}"
if [[ "$APPLE_SIGNING_IDENTITY" == "-" ]]; then
    echo 'Choose an Apple Development signing identity in Xcode.' >&2
    exit 1
fi
if [[ "$(uname -m)" != arm64 ]] || ! xcrun lipo "$1/Contents/MacOS/prism" -verify_arch arm64; then
    echo 'The updater requires a native Apple silicon shell and an arm64 Prism app.' >&2
    exit 1
fi
scratch="$(mktemp -d /private/tmp/PrismSafariBuild.XXXXXXXX)"
trap 'rm -rf "$scratch"' EXIT
"$src/../build.sh" "$1" "$scratch/local" > /dev/null
ext="$scratch/local/Prism.app/Contents/PlugIns/PrismSafari.appex"
codesign --verify --strict --deep -R '=anchor apple generic' "$ext"
if ! codesign --display --verbose=2 "$ext" 2>&1 | grep '^Authority=Apple Development: ' > /dev/null; then
    echo 'Use a local Apple Development signing identity.' >&2
    exit 1
fi

app="$scratch/Prism Safari Updater.app"
res="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$res"
ditto -c -k --keepParent --norsrc --noextattr "$ext" "$res/PrismSafari.zip"
cp -X "$src/../native/Safari.entitlements" "$res/Safari.entitlements"
cp -X "$root/packaging/macos/entitlements.plist" "$res/Prism.entitlements"
cp -X "$src/Info.plist" "$app/Contents/Info.plist"
xcrun swift -module-cache-path "$scratch/modules" "$src/Icon.swift" "$scratch/Updater.iconset"
iconutil -c icns -o "$res/Updater.icns" "$scratch/Updater.iconset"
xcrun swiftc -swift-version 5 -O -target arm64-apple-macos14.0 -parse-as-library \
    -module-cache-path "$scratch/modules" "$src/Release.swift" "$src/Updater.swift" "$src/Window.swift" \
    -o "$app/Contents/MacOS/PrismSafariUpdater"
codesign --force --sign "$APPLE_SIGNING_IDENTITY" --options runtime --timestamp=none "$app"
codesign --verify --strict --deep -R '=anchor apple generic' "$app"

if [[ $# == 2 ]]; then
    out="$2"
    mkdir "$out"
else
    out="$(mktemp -d /private/tmp/PrismSafariUpdater.XXXXXXXX)"
fi
result="$out/Prism Safari Updater.app"
ditto --norsrc --noextattr "$app" "$result"
codesign --verify --strict --deep "$result"
printf 'Built %s\n' "$result"
