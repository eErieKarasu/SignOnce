#!/bin/bash
# Use an isolated CoreSimulator device set. Never use "booted" or a paired device.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build
work="$(mktemp -d "$PWD/.build/sim.XXXXXX")"
mkdir "$work/Devices"
probe="${1:-SignOnceProbe}"
case "$probe" in
  SignOnceProbe) bundle=local.signonce.fixture.check ;;
  WidgetProbe) bundle=local.signonce.fixture.widgetprobe ;;
  *) echo "Usage: $0 [SignOnceProbe|WidgetProbe]" >&2; exit 2 ;;
esac
cp -R "Examples/$probe" "$work/source"
sim() { xcrun simctl --set "$work/Devices" "$@"; }
runtime="$(sim list runtimes -j | python3 -c 'import json,sys; print([i["identifier"] for i in json.load(sys.stdin)["runtimes"] if i["isAvailable"] and "iOS-" in i["identifier"]][-1])')"
device="$(sim create SignOnceProbe com.apple.CoreSimulator.SimDeviceType.iPhone-16 "$runtime")"
cleanup() {
  sim shutdown "$device" >/dev/null 2>&1 || true
  sim delete "$device"
}
trap cleanup EXIT
sim boot "$device"
for version in 1 2; do
  xcodebuild -quiet -project "$work/source/$probe.xcodeproj" -scheme "$probe" \
    -configuration Release -derivedDataPath "$work/DerivedData" -destination 'generic/platform=iOS Simulator' \
    CODE_SIGNING_ALLOWED=NO CURRENT_PROJECT_VERSION="$version" build
  sim bootstatus "$device" > "$work/boot.log"
  sim install "$device" "$work/DerivedData/Build/Products/Release-iphonesimulator/$probe.app"
  app="$(sim get_app_container "$device" "$bundle" app)"
  test "$(plutil -extract CFBundleVersion raw "$app/Info.plist")" = "$version"
  if [[ "$probe" = WidgetProbe ]]; then
    widget="$app/PlugIns/ProbeWidget.appex/Info.plist"
    test "$(plutil -extract CFBundleVersion raw "$widget")" = "$version"
    test "$(plutil -extract CFBundleIdentifier raw "$widget")" = "$bundle.widget"
    echo "Installed widget build $version verified."
  fi
  data="$(sim get_app_container "$device" "$bundle" data)"
  if [[ "$version" = 1 ]]; then
    mkdir -p "$data/Documents"
    printf 'SignOnce persistent data' > "$data/Documents/sentinel.txt"
  else
    test "$(cat "$data/Documents/sentinel.txt")" = 'SignOnce persistent data'
  fi
  echo "Build $version verified."
done
echo 'Simulator data preserved.'
