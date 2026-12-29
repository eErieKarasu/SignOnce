#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build
WORK="$(mktemp -d "$PWD/.build/probe.XXXXXX")"
for name in SignOnceProbe WidgetProbe; do
  cp -R "Examples/$name" "$WORK/$name"
  xcodebuild -quiet -project "$WORK/$name/$name.xcodeproj" -scheme "$name" \
    -configuration Release -derivedDataPath "$WORK/$name-dd" -destination 'generic/platform=iOS' \
    -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO build
  app="$WORK/$name-dd/Build/Products/Release-iphoneos/$name.app"
  plutil -extract CFBundleIdentifier raw "$app/Info.plist"
  if [[ "$name" = WidgetProbe ]]; then
    widget="$app/PlugIns/ProbeWidget.appex/Info.plist"
    test "$(plutil -extract CFBundleIdentifier raw "$widget")" = "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist").widget"
    test "$(plutil -extract CFBundlePackageType raw "$widget")" = 'XPC!'
    test "$(plutil -extract NSExtension.NSExtensionPointIdentifier raw "$widget")" = com.apple.widgetkit-extension
    echo "Embedded WidgetKit extension verified."
  fi
done
