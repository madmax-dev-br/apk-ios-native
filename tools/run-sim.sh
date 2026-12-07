#!/bin/zsh
# Builds APK Native, installs it on the Simulator and opens an APK, printing the VM log.
# usage: tools/run-sim.sh <apk name in the bundle | /absolute/path.apk> [seconds]
set -e
cd "$(dirname "$0")/.."
D=${SIM_UDID:-booted}
LOG=${LOG:-/tmp/apknative-console.log}
xcodebuild -project APKNative.xcodeproj -scheme APKNative -destination "generic/platform=iOS Simulator" -derivedDataPath build build 2>&1 | grep -E "error:|BUILD" | head -20
xcrun simctl terminate $D dev.madmax.apknative 2>/dev/null || true
xcrun simctl install $D build/Build/Products/Debug-iphonesimulator/APKNative.app
if [[ "$1" == /* ]]; then ARGS=(-open "$1"); else ARGS=(-autorun "$1"); fi
(SIMCTL_CHILD_APKNATIVE_STACKS=${STACKS:-} SIMCTL_CHILD_APKNATIVE_DUMP=${DUMP:-} SIMCTL_CHILD_APKNATIVE_CALLS=${CALLS:-} xcrun simctl launch --console-pty $D dev.madmax.apknative $ARGS > $LOG 2>&1 &)
sleep ${2:-12}
grep -a -A16 "\[vm\]" $LOG | grep -av "^\s*$" | tail -40 | cut -c1-300
