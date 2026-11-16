#!/bin/sh
# First-launch probe without input: N clean installs, launch, wait 30 s, no touches.
# Usage: ANDROID_SERIAL=<serial> sh scripts/android_firstlaunch_loop.sh <apk> <N>
# Prints per-run lines and one summary line: "crashes=X/N unencrypted=Y".
# Per-run logcat dumps go to $FIRSTLAUNCH_LOGDIR (default: a fresh temp dir).
# START_ANDROID_FIRSTLAUNCH_LOOP
# purpose: measure first-launch crashes and plaintext-store starts over N clean installs.
# intent: one summary line is the artifact; the device comes only from ANDROID_SERIAL.
# input: apk path, run count N. output: summary line. sideEffects: uninstalls/installs the app on the device.
# END_ANDROID_FIRSTLAUNCH_LOOP
APK=${1:?usage: android_firstlaunch_loop.sh <apk> <N>}
N=${2:?usage: android_firstlaunch_loop.sh <apk> <N>}
: "${ANDROID_SERIAL:?set ANDROID_SERIAL to the device serial}"
LOGDIR=${FIRSTLAUNCH_LOGDIR:-$(mktemp -d)}
crashes=0
unenc=0
for i in $(seq 1 "$N"); do
  adb uninstall im.barechat >/dev/null 2>&1
  adb install "$APK" >/dev/null 2>&1 || { echo "run$i INSTALL-FAIL"; continue; }
  adb logcat -c
  adb shell monkey -p im.barechat -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep 30
  pid=$(adb shell pidof im.barechat | tr -d '\r')
  adb logcat -d > "$LOGDIR/run$i.log"
  fs=$(grep -c 'Fatal signal' "$LOGDIR/run$i.log")
  cf=$(grep -c 'Check failed: did_send' "$LOGDIR/run$i.log")
  un=$(grep -c 'UNENCRYPTED' "$LOGDIR/run$i.log")
  dead=0
  if [ -z "$pid" ] || [ "$fs" -gt 0 ] || [ "$cf" -gt 0 ]; then dead=1; fi
  crashes=$((crashes + dead))
  [ "$un" -gt 0 ] && unenc=$((unenc + 1))
  echo "run$i dead=$dead fatal=$fs did_send=$cf unencrypted=$un"
done
echo "crashes=$crashes/$N unencrypted=$unenc"
