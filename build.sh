#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out="$PWD/build"
app="$out/AsciiPlay.app"
contents="$app/Contents"
ext="$contents/PlugIns/CastPreview.appex/Contents"
helper="$contents/MacOS/AsciiPlayFinder"
identity="${SIGN_IDENTITY:--}"
sdk=$(xcrun --show-sdk-path)
mkdir -p "$contents/"{MacOS,Resources,Library/LaunchAgents} "$ext/"{MacOS,Resources}
python3 bundle.py "$contents" "$ext"
xcrun swift Sources/Icon.swift "$out/AsciiPlay.iconset"
iconutil -c icns "$out/AsciiPlay.iconset" -o "$contents/Resources/AsciiPlay.icns"
for dir in "$contents" "$ext"; do
    mkdir -p "$dir/Resources/Player"
    cp Assets/* "$dir/Resources/Player/"
    cp LICENSE "$dir/Resources/LICENSE"
done
compile() {
    local destination="$1"
    shift
    for arch in arm64 x86_64; do
        xcrun swiftc -swift-version 5 -O -sdk "$sdk" -target "$arch-apple-macosx14.0" "$@" -o "$out/$arch"
    done
    xcrun lipo -create "$out/arm64" "$out/x86_64" -output "$destination"
}
compile "$contents/MacOS/AsciiPlay" Sources/{App,PlayerView,Recording,TerminalSelection}.swift
compile "$helper" -parse-as-library Sources/Finder.swift
compile "$ext/MacOS/CastPreview" -D QUICK_LOOK -application-extension -Xlinker -e -Xlinker _NSExtensionMain Sources/{Preview,PlayerView,Recording,NativeTerminal,TerminalSelection}.swift
codesign --force --options runtime --identifier org.asciiplay.finder --sign "$identity" "$helper"
codesign --force --options runtime --entitlements Preview.entitlements --sign "$identity" "$contents/PlugIns/CastPreview.appex"
codesign --force --options runtime --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
printf '%s\n' "$app"
