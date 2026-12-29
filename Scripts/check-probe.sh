#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build
WORK="$(mktemp -d "$PWD/.build/probe.XXXXXX")"
cp -R Examples/SignOnceProbe "$WORK/source"
xcodebuild -quiet -project "$WORK/source/SignOnceProbe.xcodeproj" -scheme SignOnceProbe \
  -configuration Release -derivedDataPath "$WORK/DerivedData" -destination 'generic/platform=iOS' \
  -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO build
plutil -extract CFBundleIdentifier raw "$WORK/DerivedData/Build/Products/Release-iphoneos/SignOnceProbe.app/Info.plist"
