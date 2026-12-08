#!/bin/bash
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export CLANG_MODULE_CACHE_PATH="${TMPDIR:-/tmp}/mailgeek-mac-module-cache"
bundle="$work/mailgeek.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Resources/Geek.icns Resources/GeckoMark.png "$bundle/Contents/Resources/"
cp Info.plist "$bundle/Contents/"
for arch in arm64 x86_64; do
    target="$arch-apple-macos13.0"
    xcrun clang -O2 -target "$target" -c Sources/SMTP.c -o "$work/smtp-$arch.o"
    xcrun swiftc -O -whole-module-optimization -swift-version 5 -target "$target" -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
        -import-objc-header Sources/SMTP.h Sources/*.swift "$work/smtp-$arch.o" -lcurl -o "$work/app-$arch"
done
xcrun lipo -create "$work/app-arm64" "$work/app-x86_64" -output "$bundle/Contents/MacOS/Geek"
codesign --force --sign - --identifier local.gm.PopcornMac "$bundle"
ditto --norsrc --noextattr "$bundle" ../mailgeek.app
codesign --verify --strict ../mailgeek.app
