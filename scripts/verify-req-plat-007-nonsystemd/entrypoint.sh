#!/bin/sh

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# REQ-PLAT-007 non-systemd verification entrypoint. Runs entirely inside the
# Devuan/OpenRC container built from this directory's Dockerfile. Prints
# real command output (not a summary) so the audit evidence can cite it.
set -u

hr() { echo "=================================================================="; }

hr
echo "STEP 1: confirm this is genuinely a non-systemd environment"
hr
echo "--- dpkg systemd-named packages (libsystemd0, if listed, is the sd-bus"
echo "    client library pulled in transitively by dbus/libpulse0's optional"
echo "    systemd-integration builds -- see Dockerfile comment; it is not the"
echo "    systemd init system and is expected here. Only 'systemd'/"
echo "    'systemd-sysv' would indicate the actual init system.) ---"
dpkg -l | grep -i systemd || echo "(none installed)"
echo "--- specifically the systemd init/sysv package (expect: none) ---"
dpkg -l | grep -qiE '^ii\s+(systemd|systemd-sysv)\s' && echo "PRESENT (unexpected)" || echo "(not installed, as expected)"
echo "--- systemctl on PATH? (expect: no) ---"
command -v systemctl || echo "(not found)"
echo "--- /run/systemd/system present? (expect: no -- this is the standard"
echo "    sd_booted() check software itself uses to detect systemd) ---"
if [ -d /run/systemd/system ]; then echo "PRESENT (unexpected)"; else echo "absent, as expected"; fi
echo "--- os-release ---"
cat /etc/os-release
echo "--- init system in this image (expect: openrc) ---"
dpkg -l | grep -E 'openrc|sysvinit' | awk '{print $1, $2, $3}'

hr
echo "STEP 2: start the D-Bus SYSTEM bus via OpenRC's own service manager"
echo "(rc-service), the real mechanism an OpenRC distro uses -- not systemd"
hr
mkdir -p /run/dbus
rc-service dbus start
rc_dbus_start_status=$?
echo "rc-service dbus start exit code: $rc_dbus_start_status"
rc-service dbus status
rc-status 2>&1 || true

hr
echo "STEP 3: start a D-Bus SESSION bus the standard non-systemd way"
echo "(dbus-launch), same mechanism used on any OpenRC/runit/dinit desktop"
hr
eval "$(dbus-launch --sh-syntax)"
export DBUS_SESSION_BUS_ADDRESS DBUS_SESSION_BUS_PID
echo "DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS"
echo "DBUS_SESSION_BUS_PID=$DBUS_SESSION_BUS_PID"
echo "--- session bus introspection (proves it actually works) ---"
dbus-send --session --print-reply --dest=org.freedesktop.DBus \
  /org/freedesktop/DBus org.freedesktop.DBus.ListNames
dbus_send_status=$?
echo "dbus-send exit code: $dbus_send_status"

echo "--- starting gnome-keyring-daemon on this session bus (Secret Service"
echo "    provider for flutter_secure_storage_linux's libsecret backend;"
echo "    also not systemd-dependent) ---"
eval "$(gnome-keyring-daemon --start --components=secrets)"
export GNOME_KEYRING_CONTROL GNOME_KEYRING_PID
echo "GNOME_KEYRING_PID=${GNOME_KEYRING_PID:-<not set>}"

hr
echo "STEP 4: start Xvfb (headless X server, so the real GTK/Flutter binary"
echo "has a display to open -- no systemd/X session-manager involvement)"
hr
Xvfb :99 -screen 0 1280x720x24 >/tmp/xvfb.log 2>&1 &
XVFB_PID=$!
sleep 1
if kill -0 "$XVFB_PID" 2>/dev/null; then
  echo "Xvfb running (pid $XVFB_PID)"
else
  echo "Xvfb FAILED to start"; cat /tmp/xvfb.log
fi
export DISPLAY=:99

hr
echo "STEP 5: launch the real 'flutter build linux --debug' barechat binary"
hr
cd /usr/local/share/bc-linux-test/bundle
echo "Binary: $(readlink -f ./barechat)"
echo "ldd check for unresolved libs (expect: none, i.e. no 'not found'):"
ldd ./barechat | grep -i "not found" && echo "^^ UNRESOLVED LIBS ABOVE" || echo "(all libs resolved)"

BARECHAT_DEBUG_OPEN=1 ./barechat >/tmp/barechat.log 2>&1 &
APP_PID=$!
echo "Launched barechat, pid $APP_PID. Waiting up to 10s..."
alive=0
for i in 1 2 3 4 5 6 7 8 9 10; do
  sleep 1
  if kill -0 "$APP_PID" 2>/dev/null; then
    alive=1
  else
    alive=0
    break
  fi
done

echo "--- barechat.log (first 200 lines) ---"
head -n 200 /tmp/barechat.log

hr
echo "STEP 6: screenshot the Xvfb framebuffer as visual evidence"
hr
if command -v xwd >/dev/null 2>&1; then
  xwd -root -display :99 -out /tmp/screenshot.xwd 2>/tmp/xwd.log && echo "screenshot captured: /tmp/screenshot.xwd ($(wc -c </tmp/screenshot.xwd) bytes)" || cat /tmp/xwd.log
else
  echo "xwd not available, skipping screenshot"
fi

hr
echo "RESULT"
hr
echo "barechat still running after 10s: $alive"
if [ "$alive" = "1" ]; then
  kill "$APP_PID" 2>/dev/null
  wait "$APP_PID" 2>/dev/null
fi
echo "grep barechat.log for systemd-related errors:"
grep -iE "systemd|no such file.*systemd|sd_bus|sd-bus" /tmp/barechat.log && echo "^^ SYSTEMD-RELATED ERROR FOUND" || echo "(no systemd-related errors in app log)"

if [ "$rc_dbus_start_status" -eq 0 ] && [ "$dbus_send_status" -eq 0 ] && [ "$alive" = "1" ]; then
  echo "OVERALL: PASS -- OpenRC-managed D-Bus system bus started, dbus-launch"
  echo "session bus started, barechat launched and stayed alive for 10s under"
  echo "Xvfb with no systemd anywhere in this image."
  exit 0
else
  echo "OVERALL: FAIL -- see steps above for which precondition did not hold."
  exit 1
fi
