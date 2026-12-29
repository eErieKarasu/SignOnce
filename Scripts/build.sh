#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache" SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"
swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP="$PWD/dist/SignOnce.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
install -m 755 "$BIN/SignOnce" "$APP/Contents/MacOS/SignOnce"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ -d "$DEVELOPER_DIR/../Applications/Icon Composer.app" ]]; then
    # Include the layered artwork and a full ICNS for macOS 14 and 15.
    xcrun actool Resources/AppIcon.icon --app-icon AppIcon --compile "$APP/Contents/Resources" \
        --platform macosx --target-device mac --minimum-deployment-target 14.0 \
        --standalone-icon-behavior all --output-partial-info-plist .build/AppIcon.plist \
        --output-format human-readable-text --warnings --errors
    plutil -insert CFBundleIconName -string AppIcon "$APP/Contents/Info.plist"
else
    swift Scripts/Icon.swift .build/AppIcon.iconset
    iconutil -c icns .build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
fi
codesign --force --sign - --identifier local.signonce.menubar "$APP"
codesign --verify --deep --strict "$APP"
echo "$APP"
