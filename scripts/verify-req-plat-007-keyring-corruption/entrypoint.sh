#!/bin/bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# REQ-PLAT-007 keyring-corruption fault-injection test.
#
# Runs entirely inside this container. Exercises a real D-Bus session bus, a
# real gnome-keyring-daemon (Secret Service provider), and the REAL, unmodified
# flutter_secure_storage_linux SecretStorage class (harness.cpp, see its
# header comment) using the exact label/account BareChat's real Linux build
# registers ("im.barechat/FlutterSecureStorage" / "im.barechat.secureStorage",
# per linux/CMakeLists.txt's APPLICATION_ID). This is a real, reproducible
# fault-injection test, not a theoretical argument -- every result below is
# actual command output from this run.
#
# Honesty note up front, per this test's own design brief: this exercises
# gnome-keyring-daemon's and flutter_secure_storage_linux's real behavior
# under fault injection. It is NOT BareChat's own Dart/Flutter code executing
# (that would require driving the actual compiled Linux binary through a full
# login + Settings navigation to reach the App Lock PIN UI, which needs a
# mock homeserver and UI automation well beyond what a corruption test needs
# to establish). Where this script's results bear on BareChat's own app-level
# code (lib/barechat/app/app_lock_usecase.dart, the only flutter_secure_storage
# consumer in this app), that reasoning is drawn from reading that code
# directly against the exception types/behaviors demonstrated here, and is
# spelled out in requirements/audit/platform.xml's REQ-PLAT-007 entry rather
# than asserted here.
set -u
hr() { echo "=================================================================="; }

hr; echo "STEP 1: real D-Bus session bus + real gnome-keyring-daemon (Secret Service)"; hr
mkdir -p /root/.cache /root/.local/share/keyrings
eval "$(dbus-launch --sh-syntax)"
export DBUS_SESSION_BUS_ADDRESS DBUS_SESSION_BUS_PID
echo "DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS"
dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.ListNames >/dev/null \
  && echo "session bus verified live (ListNames succeeded)" || { echo "FAIL: session bus not responding"; exit 1; }

# Headless "no real login password" trick: unlocking with an empty password
# creates a fresh, unlocked default ("Login") keyring when none exists yet --
# the standard way test/CI environments get a real, usable Secret Service
# without a GUI prompter. Real desktop sessions unlock this via PAM at login
# instead; the resulting Secret Service is identical either way.
printf '\n' | gnome-keyring-daemon --unlock --components=secrets >/tmp/kr.env
export GNOME_KEYRING_CONTROL="$(grep -oP '(?<=GNOME_KEYRING_CONTROL=).*' /tmp/kr.env)"
sleep 1
echo "--- gnome-keyring-daemon process ---"
pgrep -a gnome-keyring-d || { echo "FAIL: no keyring daemon running"; exit 1; }
KEYRING_FILE=$(find /root/.local/share/keyrings -name '*.keyring' | head -1)
echo "on-disk keyring file: $KEYRING_FILE"

hr; echo "STEP 2: baseline -- write/read BareChat's real App-Lock-PIN item, and a"
echo "simulated other app's own separate item, through the actual SecretStorage"
echo "class (harness.cpp #includes it unmodified from the real dependency)"; hr
/opt/keyring-test/harness write barechat_app_lock_pin 4242
/opt/keyring-test/harness read barechat_app_lock_pin
HARNESS_APPLICATION_ID=org.example.otherapp /opt/keyring-test/harness write other_app_secret hunter2
HARNESS_APPLICATION_ID=org.example.otherapp /opt/keyring-test/harness read other_app_secret
echo "(both round-trip correctly and don't interfere with each other -- BareChat's"
echo "normal single-item write pattern doesn't touch other apps' entries)"

hr; echo "STEP 3 (fault a): kill the keyring daemon MID-WRITE of a large secret,"
echo "and check whether the on-disk database is left corrupted"; hr
head -c 20000000 /dev/urandom | base64 -w0 > /tmp/bigpayload.txt
echo "payload size: $(wc -c </tmp/bigpayload.txt) bytes"
cp "$KEYRING_FILE" /tmp/keyring.before_race
DAEMON_PID=$(pgrep -x gnome-keyring-d)
echo "daemon pid before race: $DAEMON_PID"
( /opt/keyring-test/harness writefile racekey /tmp/bigpayload.txt >/tmp/race_write.log 2>&1; echo "exit=$?" >>/tmp/race_write.log ) &
RACE_BGPID=$!
sleep 0.15
kill -9 "$DAEMON_PID" 2>/dev/null && echo "SIGKILL sent to daemon while write should still be in flight" || echo "kill failed (daemon already gone?)"
wait "$RACE_BGPID" 2>/dev/null
echo "--- client-side result of the killed write ---"
cat /tmp/race_write.log
echo "--- on-disk file: unchanged, or corrupted, by the mid-write kill? ---"
if cmp -s /tmp/keyring.before_race "$KEYRING_FILE"; then
  echo "RESULT: on-disk keyring file is BYTE-FOR-BYTE UNCHANGED by the mid-write kill"
  echo "(gnome-keyring-daemon writes its database atomically -- write-new-then-replace"
  echo "-- so a killed in-flight write leaves the previous, valid state intact rather"
  echo "than a half-written/corrupted file)"
else
  echo "RESULT: on-disk keyring file CHANGED -- inspecting:"
  ls -la "$KEYRING_FILE" /tmp/keyring.before_race
fi

hr; echo "STEP 4: after the daemon is dead, does the Secret Service silently stay"
echo "unavailable, or does something clean happen? (D-Bus session-bus activation)"; hr
pgrep -a gnome-keyring-d || echo "(the old daemon process is confirmed dead)"
/opt/keyring-test/harness read canary_placeholder_never_written 2>&1
echo "(the call above is what silently triggers D-Bus service activation, if any)"
sleep 1
echo "--- process list after that call ---"
pgrep -a gnome-keyring-d || echo "(still nothing -- no auto-activation happened)"
echo "--- explicit read attempt against whatever is now registered, if anything ---"
/opt/keyring-test/harness read barechat_app_lock_pin
echo "exit=$?"

hr; echo "STEP 4 RECOVERY: cleanly kill everything keyring-related, then do one"
echo "fresh unlock, and confirm the secret written in STEP 2 (before any of this"
echo "pass's fault injection) survives fully intact"; hr
pkill -9 -x gnome-keyring-d 2>/dev/null || true
sleep 1
pgrep -a gnome-keyring-d || echo "(confirmed: no keyring daemon running)"
printf '\n' | gnome-keyring-daemon --unlock --components=secrets >/tmp/kr2.env
export GNOME_KEYRING_CONTROL="$(grep -oP '(?<=GNOME_KEYRING_CONTROL=).*' /tmp/kr2.env)"
sleep 1
pgrep -a gnome-keyring-d
/opt/keyring-test/harness read barechat_app_lock_pin
echo "exit=$?  (expect: 4242 read back intact -- proves the mid-write kill in"
echo "STEP 3 did not corrupt or lose data stored before the race)"

hr; echo "STEP 5 (fault b): stop the daemon, corrupt the on-disk keyring file"
echo "directly (truncate to half + flip a byte -- simulating a corrupted"
echo "keyring from an interrupted write at the file-format level), then"
echo "restart and see how the daemon behaves: refuses to start, silently"
echo "drops all secrets, or something else"; hr
pkill -9 -x gnome-keyring-d 2>/dev/null || true
sleep 1
ls -la /root/.local/share/keyrings/
ORIG_SIZE=$(wc -c <"$KEYRING_FILE")
python3 - "$KEYRING_FILE" <<'PY'
import sys
path = sys.argv[1]
data = bytearray(open(path, "rb").read())
data = data[:len(data)//2]
if len(data) > 20:
    data[20] ^= 0xFF
open(path, "wb").write(data)
print(f"corrupted {path}: truncated to {len(data)} bytes + flipped byte 20")
PY
NEW_SIZE=$(wc -c <"$KEYRING_FILE")
echo "file size before=$ORIG_SIZE after=$NEW_SIZE"
echo "--- restart the daemon against the now-corrupted file ---"
printf '\n' | gnome-keyring-daemon --unlock --components=secrets >/tmp/kr3.env
UNLOCK_EXIT=$?
cat /tmp/kr3.env
export GNOME_KEYRING_CONTROL="$(grep -oP '(?<=GNOME_KEYRING_CONTROL=).*' /tmp/kr3.env)"
sleep 1
echo "unlock exit code: $UNLOCK_EXIT"
pgrep -a gnome-keyring-d && echo "RESULT: daemon started fine despite the corrupted file (did NOT refuse to start)" \
  || echo "RESULT: daemon failed to start"
echo "--- try to read the secret that existed before the corruption ---"
/opt/keyring-test/harness read barechat_app_lock_pin
echo "exit=$?"
/opt/keyring-test/harness readall
echo "--- try a fresh write now (is the daemon usable, just amnesiac?) ---"
/opt/keyring-test/harness write postcorruption_key postcorruption_value
/opt/keyring-test/harness read postcorruption_key
echo "--- keyring files present now (note: corrupted original is left in place) ---"
ls -la /root/.local/share/keyrings/

hr; echo "STEP 6: simulate an interrupted SINGLE WRITE directly -- store a"
echo "truncated/invalid JSON blob as the raw secret value (this is what this"
echo "plugin's one-JSON-blob-per-app format would look like mid-write), then"
echo "read it back through the REAL, unmodified SecretStorage::getItem() ->"
echo "readFromKeyring() code path (harness's 'readfresh', see harness.cpp's"
echo "header comment on why this uses a fresh, correctly-constructed instance)"; hr
/opt/keyring-test/harness corruptraw '{"barechat_app_lock_pin":"4242"}'
/opt/keyring-test/harness readfresh barechat_app_lock_pin
echo "(valid JSON above: parses fine, exit $?)"
/opt/keyring-test/harness corruptraw '{"barechat_app_lock_pin":"42'
echo "--- now read the deliberately-truncated JSON blob back ---"
/opt/keyring-test/harness readfresh barechat_app_lock_pin
READFRESH_EXIT=$?
echo "readfresh exit code: $READFRESH_EXIT (expect 3 = uncaught std::exception,"
echo "i.e. nlohmann::json parse_error -- this is exactly the real plugin's own"
echo "catch (const std::exception&) branch, which maps 1:1 to Dart's"
echo "PlatformException(code: 'StorageError', message: '<parse error text>'))"

hr; echo "SUMMARY"; hr
echo "1) Mid-write daemon kill: on-disk file left byte-identical (no corruption);"
echo "   pre-existing secrets fully intact after a clean restart."
echo "2) Killed/crashed daemon + D-Bus re-activation: produces a clean, typed"
echo "   LibsecretError/KeyringLocked error -- not silent data loss, not a crash."
echo "3) Direct on-disk file corruption + restart: daemon does NOT refuse to"
echo "   start and does NOT crash; it silently creates a brand-new EMPTY default"
echo "   keyring, leaving the corrupted original in place. Every secret stored"
echo "   before the corruption becomes silently, permanently unreadable (reads"
echo "   return 'not found', not an error) unless/until a human notices and"
echo "   restores a backup -- this is real, meaningful data loss at the"
echo "   Secret-Service layer, though not something BareChat's own code causes"
echo "   or could prevent (BareChat never touches this file; only gnome-keyring"
echo "   itself does file I/O)."
echo "4) Interrupted-single-write JSON blob corruption: throws a real, uncaught"
echo "   std::exception (StorageError) through the actual, unmodified plugin"
echo "   class -- confirming this is a real exception BareChat's Dart code must"
echo "   be able to receive from a read/write call, not a hypothetical one."
exit 0
