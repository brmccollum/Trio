#!/bin/bash
# Opens a simulated "Start phone" on this Mac running Dock Timer, to be the starter for your real
# iPhone (the finish phone). With --both it also opens a simulated "Finish phone" about 500 m away.
#
#   bash scripts/two-phone-sim.sh          # start phone only; your iPhone is the finish phone
#   bash scripts/two-phone-sim.sh --both   # two simulated phones
#
# Then: finish phone > link icon > Show a link code. Start phone > link icon > type the code >
# Be the starter. When both show a green dot, click START on the Start phone.
set -euo pipefail
cd "$(dirname "$0")/.."
DERIVED="${TMPDIR:-/tmp}/docktimer-sim"

device_id() {
  xcrun simctl list devices available -j | python3 -c '
import json, sys
name = sys.argv[1]
for runtime, devices in json.load(sys.stdin)["devices"].items():
    for d in devices:
        if d["name"] == name:
            print(d["udid"]); sys.exit()' "$1"
}

make_device() {
  local id; id=$(device_id "$1")
  if [ -z "$id" ]; then
    local runtime
    runtime=$(xcrun simctl list runtimes available -j | python3 -c '
import json, sys
ios = [r for r in json.load(sys.stdin)["runtimes"] if r["platform"] == "iOS"]
print(sorted(ios, key=lambda r: [int(x) for x in r["version"].split(".")])[-1]["identifier"])')
    id=$(xcrun simctl create "$1" com.apple.CoreSimulator.SimDeviceType.iPhone-16 "$runtime")
  fi
  echo "$id"
}

echo "Building Dock Timer for the simulator…"
xcodebuild -project DockTimer.xcodeproj -scheme DockTimer -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$DERIVED" build -quiet
APP="$DERIVED/Build/Products/Debug-iphonesimulator/DockTimer.app"
BUNDLE=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")

BOTH=false
[ "${1:-}" = "--both" ] && BOTH=true
START=$(make_device "Start phone")
PHONES="$START"
if $BOTH; then
  FINISH=$(make_device "Finish phone")
  PHONES="$FINISH $START"
else
  # One simulator is enough when your own iPhone is the finish phone.
  OLD=$(device_id "Finish phone"); [ -n "$OLD" ] && xcrun simctl shutdown "$OLD" 2>/dev/null || true
fi
open -a Simulator
for id in $PHONES; do
  xcrun simctl boot "$id" 2>/dev/null || true
  xcrun simctl bootstatus "$id" -b >/dev/null
  xcrun simctl install "$id" "$APP"
  xcrun simctl privacy "$id" grant location "$BUNDLE"
done
# A start line about 500 m from a dock.
xcrun simctl location "$START" set 49.28720,-123.12070
if $BOTH; then
  xcrun simctl location "$FINISH" set 49.28270,-123.12070
  xcrun simctl spawn "$FINISH" defaults write "$BUNDLE" labsOn -bool true
  xcrun simctl spawn "$FINISH" defaults write "$BUNDLE" labsTagging -bool true
fi
for id in $PHONES; do
  xcrun simctl terminate "$id" "$BUNDLE" 2>/dev/null || true
  xcrun simctl launch "$id" "$BUNDLE" >/dev/null
  installed=$(xcrun simctl get_app_container "$id" "$BUNDLE" app)
  version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$installed/Info.plist")
  build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$installed/Info.plist")
  executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$installed/Info.plist")
  fingerprint=$(shasum -a 256 "$installed/$executable" | cut -c 1-12)
  name="Start phone"
  if [ "$id" != "$START" ]; then name="Finish phone"; fi
  echo "$name is running Dock Timer $version (build $build, executable $fingerprint)."
done
cat <<'TXT'

The simulated Start phone is open in the Simulator app.
  1. Finish phone (your iPhone, or the simulated one with --both): tap the link icon > Show a link code.
  2. Start phone: click the link icon > type that code > Be the starter.
  3. Wait for the green dot on both, then click START on the Start phone.
     The finish phone's clock starts by itself.
  4. Tap a finish or two, hold STOP, Reset, then open History. With Labs GPS tagging on, the race
     shows the course length from the two phones' GPS positions (the simulator is placed at a
     made-up spot, so with a real phone that number will be nonsense).
TXT
