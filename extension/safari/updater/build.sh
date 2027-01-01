#!/bin/bash
# Build locally, without replacing Prism or installing the updater.
set -euo pipefail
if [[ $# -gt 1 ]]; then
    echo 'Usage: extension/safari/updater/build.sh [new-output-directory]' >&2
    exit 2
fi
src="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$src/../../.." && pwd)"
export APPLE_SIGNING_IDENTITY="${APPLE_SIGNING_IDENTITY:-Apple Development}"
if [[ "$APPLE_SIGNING_IDENTITY" == "-" ]]; then
    echo 'Choose an Apple Development signing identity in Xcode.' >&2
    exit 1
fi
if [[ "$(uname -m)" != arm64 ]]; then
    echo 'The updater requires a native Apple silicon shell.' >&2
    exit 1
fi
if [[ ! -x /opt/homebrew/bin/gh && ! -x /usr/local/bin/gh ]]; then
    echo 'Install GitHub CLI to verify Prism releases. No login is needed.' >&2
    exit 1
fi
scratch="$(mktemp -d /private/tmp/PrismSafariBuild.XXXXXXXX)"
trap 'rm -rf "$scratch"' EXIT
app="$scratch/Prism Safari Updater.app"
res="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$res"
/usr/bin/python3 -I -S "$src/overlay.py" prepare "$root" "$res"
cp -X "$src"/{overlay,rebuild,toolchain,verify_source}.py "$res/"
cp -X "$src/Info.plist" "$app/Contents/Info.plist"
xcrun swift -module-cache-path "$scratch/modules" "$src/Icon.swift" "$scratch/Updater.iconset"
iconutil -c icns -o "$res/Updater.icns" "$scratch/Updater.iconset"
xcrun swiftc -swift-version 5 -O -target arm64-apple-macos14.0 -parse-as-library \
    -module-cache-path "$scratch/modules" "$src/Release.swift" "$src/Updater.swift" "$src/Window.swift" \
    -o "$app/Contents/MacOS/PrismSafariUpdater"
codesign --force --sign "$APPLE_SIGNING_IDENTITY" --options runtime --timestamp=none "$app"
codesign --verify --strict --deep -R '=anchor apple generic' "$app"

if ! codesign --display --verbose=2 "$app" 2>&1 | grep '^Authority=Apple Development: ' > /dev/null; then
    echo 'Use a local Apple Development signing identity.' >&2
    exit 1
fi

if [[ $# == 1 ]]; then
    out="$1"
    mkdir "$out"
else
    out="$(mktemp -d /private/tmp/PrismSafariUpdater.XXXXXXXX)"
fi
result="$out/Prism Safari Updater.app"
ditto --norsrc --noextattr "$app" "$result"
codesign --verify --strict --deep "$result"
printf 'Built %s\n' "$result"
