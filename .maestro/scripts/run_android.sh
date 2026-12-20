#!/usr/bin/env bash
# Runs the Maestro flows on the booted emulator (called by
# .github/workflows/e2e-android.yml inside android-emulator-runner).
#
# One automatic retry. A run that passes only on the retry is reported as
# flaky (a warning plus the job summary) and its artifacts are kept, so it
# is not mistaken for a clean pass.
set -euo pipefail
: "${APK:?APK is required}" "${INVITE_CODE:?INVITE_CODE is required}"

OUT=build/maestro
FLOWS=.maestro/flows
rm -rf "$OUT"
mkdir -p "$OUT"

summary() {
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then echo "$1" >>"$GITHUB_STEP_SUMMARY"; fi
}

# Flow names that failed in a JUnit report (comma separated).
failed_flows() {
  python3 - "$1" <<'PY'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print("(no report)")
    sys.exit(0)
names = [c.get("name", "?") for c in root.iter("testcase")
         if c.find("failure") is not None or c.find("error") is not None]
print(", ".join(names) or "(none listed)")
PY
}

run_flows() {
  local n=$1
  maestro test \
    --format junit --output "$OUT/attempt$n.xml" \
    --test-output-dir "$OUT/attempt$n" \
    --debug-output "$OUT/attempt$n-debug" \
    -e INVITE_CODE="$INVITE_CODE" \
    "$FLOWS"
}

adb install -r "$APK"
# Inside the Madarao camera bounds (kMadarao.center in lib/resorts.dart).
adb emu geo fix 138.2850 36.8536

# Evidence for subflows/dismiss_always_prompt.yaml: with `all: allow` the
# app should hold background location ("always"), so its own upgrade
# prompt never appears. The last flow to run decides what is granted.
background_grant() {
  adb shell dumpsys package ski.yukiai.app |
    grep -m1 'android.permission.ACCESS_BACKGROUND_LOCATION: granted=' |
    sed 's/^ *//' || echo "ACCESS_BACKGROUND_LOCATION: not listed"
}

start=$(date +%s)
if run_flows 1; then
  summary "### UI tests (Android): all flows passed on the first attempt in $(( $(date +%s) - start ))s"
  summary "After the last flow: $(background_grant)"
  rm -rf "$OUT" # nothing worth keeping
  exit 0
fi

failed=$(failed_flows "$OUT/attempt1.xml")
echo "::warning title=UI test retry::First attempt failed ($failed); retrying once."
if run_flows 2; then
  echo "::warning title=Flaky UI test::Passed only on retry: $failed. Treat as unstable and fix it."
  summary "### UI tests (Android): FLAKY - passed only on retry"
  summary "Failed on the first attempt: $failed. Recordings and logs are in the e2e-android artifact."
  exit 0
fi

summary "### UI tests (Android): FAILED on both attempts"
summary "First attempt: $failed. Second attempt: $(failed_flows "$OUT/attempt2.xml")."
exit 1
