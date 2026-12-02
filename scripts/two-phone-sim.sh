#!/bin/bash
# Opens two simulated iPhones on this Mac, both running Dock Timer, to try the starter-phone link
# with the mouse: "Finish phone" (Labs GPS tagging on) and "Start phone" placed about 500 m away.
#
#   bash scripts/two-phone-sim.sh
#
# Then: Finish phone > link icon > Show a link code. Start phone > link icon > type the code >
# Be the starter. When both show a green dot, click START on the Start phone.
set -euo pipefail
cd "$(dirname "$0")/.."
BUNDLE=com.example.DockTimer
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

FINISH=$(make_device "Finish phone")
START=$(make_device "Start phone")
open -a Simulator
for id in "$FINISH" "$START"; do
  xcrun simctl boot "$id" 2>/dev/null || true
  xcrun simctl bootstatus "$id" -b >/dev/null
  xcrun simctl install "$id" "$APP"
  xcrun simctl privacy "$id" grant location "$BUNDLE"
done
# A dock and a start line about 500 m apart.
xcrun simctl location "$FINISH" set 49.28270,-123.12070
xcrun simctl location "$START" set 49.28720,-123.12070
xcrun simctl spawn "$FINISH" defaults write "$BUNDLE" labsOn -bool true
xcrun simctl spawn "$FINISH" defaults write "$BUNDLE" labsTagging -bool true
for id in "$FINISH" "$START"; do
  xcrun simctl terminate "$id" "$BUNDLE" 2>/dev/null || true
  xcrun simctl launch "$id" "$BUNDLE" >/dev/null
done
cat <<'TXT'

Two simulated iPhones are open in the Simulator app (use Window menu to bring each forward).
  1. Finish phone: tap the link icon (top right) > Show a link code.
  2. Start phone:  tap the link icon > type that code > Be the starter.
  3. Wait for the green dot on both, then click START on the Start phone.
     The Finish phone's clock starts by itself.
  4. Tap a finish or two on the Finish phone, hold STOP, Reset, then open History:
     the race shows "Course ≈ 500 m" from the two phones' GPS positions.
TXT
