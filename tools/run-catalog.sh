#!/bin/zsh
# Opens every APK of the apk-browser-lab catalog (apk-web/fixtures/catalog.json) in the Simulator,
# one at a time, and saves a screenshot plus the VM log of each.
# usage: tools/run-catalog.sh [out dir] [seconds per app] [name filter]
cd "$(dirname "$0")/.."
D=${SIM_UDID:-booted}
FIX=$(cd "${FIXTURES:-../apk-web/fixtures}" && pwd)   # absolute: the app opens it from its own working directory
OUT=${1:-/tmp/apknative-catalog}; SECS=${2:-15}; FILTER=${3:-}
mkdir -p $OUT
[[ -n "$NOBUILD" ]] || { xcodebuild -project APKNative.xcodeproj -scheme APKNative -destination "generic/platform=iOS Simulator" -derivedDataPath build build 2>&1 | grep -E "error:|BUILD" | head -20 | tee /dev/stderr | grep -q "BUILD SUCCEEDED" || exit 1
  xcrun simctl install $D build/Build/Products/Debug-iphonesimulator/APKNative.app; }
for f in $(python3 -c "import json;[print(x['file']) for x in json.load(open('$FIX/catalog.json'))['scenarios']]"); do
  [[ -n "$FILTER" && "$f" != *$FILTER* ]] && continue
  n=${f%.apk}
  xcrun simctl terminate $D dev.madmax.apknative 2>/dev/null
  (SIMCTL_CHILD_APKNATIVE_DUMP=${DUMP:-} xcrun simctl launch --console-pty $D dev.madmax.apknative -open "$FIX/$f" > $OUT/$n.log 2>&1 &)
  sleep $SECS
  xcrun simctl io $D screenshot $OUT/$n.png >/dev/null 2>&1
  fails=$(grep -ac "^\[vm\] FALHA" $OUT/$n.log)
  first=$(grep -a "^\[vm\] FALHA" $OUT/$n.log | head -1 | cut -c1-160)
  echo "$n fails=$fails $first"
done
xcrun simctl terminate $D dev.madmax.apknative 2>/dev/null
