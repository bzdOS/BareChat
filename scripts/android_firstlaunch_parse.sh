#!/bin/sh
# Pure parsing helpers for android_firstlaunch_loop.sh; no device access here.
# START_ANDROID_FIRSTLAUNCH_PARSE
# purpose: classify one launch from its logcat text and its store json text, and format the summary line.
# intent: keep the device-facing loop thin so every verdict is testable offline.
# input: file paths (logcat dump, store json) or counters. output: 0/1 verdict or summary line on stdout.
# sideEffects: none.
# END_ANDROID_FIRSTLAUNCH_PARSE

# errscreen_verdict <logcat-file>: prints 1 when "BAREMAIN 8" is absent or "StoreKeyUnavailable" is present, else 0.
fl_errscreen() {
  if grep -q 'StoreKeyUnavailable' "$1" || ! grep -q 'BAREMAIN 8' "$1"; then echo 1; else echo 0; fi
}

# fl_plaintext <store-json-file>: prints 1 when the key marker "store-cipher-key-v1" is missing (empty or absent file included), else 0.
fl_plaintext() {
  if [ -s "$1" ] && grep -q 'store-cipher-key-v1' "$1"; then echo 0; else echo 1; fi
}

# fl_store_state <read-output-file>: prints "unmeasured" when run-as could not read the store (a release APK is not
# debuggable: "run-as: package not debuggable" or any other run-as error), else "ok". The check is then not measured.
fl_store_state() {
  if grep -qi 'run-as:' "$1" 2>/dev/null; then echo unmeasured; else echo ok; fi
}

# fl_summary <crashes> <N> <errscreen> <plaintext> <unmeasured> <unencrypted>: prints the final summary line.
fl_summary() {
  echo "crashes=$1/$2 errscreen=$3 plaintext=$4 unmeasured=$5 unencrypted=$6"
}

# fl_exit_code <crashes> <errscreen> <plaintext> <unmeasured>: 1 when crashes/errscreen/plaintext > 0, else 3 when
# the encryption check was unmeasured in any run, else 0.
fl_exit_code() {
  if [ "$1" -gt 0 ] || [ "$2" -gt 0 ] || [ "$3" -gt 0 ]; then echo 1
  elif [ "$4" -gt 0 ]; then echo 3
  else echo 0; fi
}
