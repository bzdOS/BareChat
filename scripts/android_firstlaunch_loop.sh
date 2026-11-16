#!/bin/sh
# First-launch probe without input: N clean installs, launch, wait 30 s, no touches.
# Usage: ANDROID_SERIAL=<serial> sh scripts/android_firstlaunch_loop.sh <apk> <N>
# Prints per-run lines and one summary line:
#   "crashes=X/N errscreen=E plaintext=P unmeasured=U unencrypted=Y".
# When run-as cannot read the store (non-debuggable release APK) the run reports store=unmeasured and is NOT
# counted as plaintext.
# Exit codes: 0 all clean and the encryption check measured; 1 crashes, errscreen or plaintext > 0;
# 3 everything else clean but the encryption check was unmeasured in at least one run.
# Per-run logcat dumps go to $FIRSTLAUNCH_LOGDIR (default: a fresh temp dir).
# START_ANDROID_FIRSTLAUNCH_LOOP
# purpose: measure first-launch crashes and plaintext-store starts over N clean installs.
# intent: one summary line is the artifact; the device comes only from ANDROID_SERIAL.
# errscreen: no "BAREMAIN 8" or a "StoreKeyUnavailable" in logcat; plaintext: store json lacks the cipher-key marker.
# input: apk path, run count N. output: summary line. sideEffects: uninstalls/installs the app on the device.
# END_ANDROID_FIRSTLAUNCH_LOOP
APK=${1:?usage: android_firstlaunch_loop.sh <apk> <N>}
N=${2:?usage: android_firstlaunch_loop.sh <apk> <N>}
: "${ANDROID_SERIAL:?set ANDROID_SERIAL to the device serial}"
. "$(dirname "$0")/android_firstlaunch_parse.sh"
LOGDIR=${FIRSTLAUNCH_LOGDIR:-$(mktemp -d)}
crashes=0
unenc=0
errs=0
plain=0
unm=0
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
  adb shell run-as im.barechat cat app_flutter/barechat.db/barechat-store.json > "$LOGDIR/run$i.store.json" 2>&1
  es=$(fl_errscreen "$LOGDIR/run$i.log")
  ss=$(fl_store_state "$LOGDIR/run$i.store.json")
  if [ "$ss" = unmeasured ]; then pt=0; unm=$((unm + 1)); else pt=$(fl_plaintext "$LOGDIR/run$i.store.json"); fi
  errs=$((errs + es))
  plain=$((plain + pt))
  dead=0
  if [ -z "$pid" ] || [ "$fs" -gt 0 ] || [ "$cf" -gt 0 ]; then dead=1; fi
  crashes=$((crashes + dead))
  [ "$un" -gt 0 ] && unenc=$((unenc + 1))
  echo "run$i dead=$dead fatal=$fs did_send=$cf unencrypted=$un errscreen=$es plaintext=$pt store=$ss"
done
fl_summary "$crashes" "$N" "$errs" "$plain" "$unm" "$unenc"
exit "$(fl_exit_code "$crashes" "$errs" "$plain" "$unm")"
