#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
# Prefer a newer standalone SDK when xcode-select points at Xcode 15.
if [[ -z "${DEVELOPER_DIR:-}" && -d /Library/Developer/CommandLineTools/SDKs/MacOSX15.sdk ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
sdk=$(xcrun --sdk macosx --show-sdk-path)
mkdir -p .build/modules .build/SnowAir.iconset dist
flags=(-sdk "$sdk" -swift-version 5 -module-cache-path "$PWD/.build/modules")
host=$(uname -m)
bridge=(-import-objc-header Native/Bridge.h)
mode="${1:-release}"
build_deck() {
    xcrun clang++ -target "$1-apple-macos15.0" -isysroot "$sdk" -std=c++17 -O2 -c Native/PptxWriter.cpp -o ".build/deck-$mode-$1.o"
}
case "$mode" in
    test)
        build_deck "$host"
        xcrun swiftc "${flags[@]}" "${bridge[@]}" -target "$host-apple-macos15.0" -whole-module-optimization -D TESTING Sources/*.swift Tests/*.swift ".build/deck-$mode-$host.o" -lc++ -o .build/tests
        .build/tests
        exit ;;
    check)
        xcrun swiftc "${flags[@]}" "${bridge[@]}" -target "$host-apple-macos15.0" -typecheck -whole-module-optimization Sources/*.swift
        exit ;;
    release) archs=(x86_64 arm64) ;;
    debug) archs=("$host") ;;
    *) echo 'Usage: ./build.sh [check|test|debug|release]' >&2; exit 1 ;;
esac
bins=()
for arch in "${archs[@]}"; do
    echo "Building SnowAir ($arch)"
    build_deck "$arch"
    xcrun swiftc "${flags[@]}" "${bridge[@]}" -target "$arch-apple-macos15.0" -O -whole-module-optimization Sources/*.swift ".build/deck-$mode-$arch.o" -lc++ -o ".build/SnowAir-$arch"
    bins+=(".build/SnowAir-$arch")
done
app=dist/SnowAir.app
mkdir -p "$app/Contents/"{MacOS,Resources}
xcrun lipo -create "${bins[@]}" -output "$app/Contents/MacOS/SnowAir"
cp Resources/Info.plist "$app/Contents/"
if [[ -n "${SNOWAIR_VERSION:-}" ]]; then
    plist="$app/Contents/Info.plist"
    plutil -replace CFBundleShortVersionString -string "${SNOWAIR_VERSION%%-*}" "$plist"
    plutil -insert SnowAirDisplayVersion -string "$SNOWAIR_VERSION" "$plist"
    plutil -replace CFBundleVersion -string "${GITHUB_RUN_NUMBER:-1}" "$plist"
fi
cp Resources/SnowAir.svg Resources/SnowAirIcons.ttf LICENSE NOTICE "$app/Contents/Resources/"
icon="$app/Contents/Resources/SnowAir.icns"
if [[ ! -s "$icon" || Resources/SnowAir.svg -nt "$icon" || Scripts/Icon.swift -nt "$icon" ]]; then
    xcrun swiftc "${flags[@]}" -target "$host-apple-macos15.0" Scripts/Icon.swift -o .build/icon
    .build/icon
    iconutil -c icns .build/SnowAir.iconset -o "$icon"
fi
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ ${#archs[@]} == 2 ]]; then
    ditto -c -k --keepParent "$app" dist/SnowAir-Mac.zip
fi
echo "$PWD/$app"
