#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_A11Y_SESSION_BUS
# purpose: The accessibility bus of one D-Bus session: started by D-Bus activation of org.a11y.Bus on that session's
#   bus, it runs a dbus-daemon with the AT-SPI configuration and answers org.a11y.Bus.GetAddress with its address, as
#   at-spi-bus-launcher does, until the session's bus goes away.
# intent: A scenario step runs as a service of the caller's systemd user manager (run_unit.sh), and inside a user unit
#   at-spi-bus-launcher starts the accessibility bus with dbus-broker, which activates the AT-SPI registry through
#   systemd asked for on the session bus; the app's session bus is a private dbus-run-session bus without systemd, so
#   the registry never starts. One bus for the whole step (AT_SPI_BUS_ADDRESS) fixed that but put every app instance of
#   the step on it: instance B, its file portal and the portals of instances already stopped were all listed next to
#   the one under test, and a read of "every application but barechat" (the file chooser) walked them all at 3 s per
#   call that did not answer, past the 6 s a check has (12.12, media_send_file red with the chooser on screen). This
#   service gives each session its own bus again, as the launcher did with dbus-daemon: the app, its portals and the
#   reader that takes the app's session bus meet there and nowhere else, and the bus ends with the session.
# input: a11y_session_bus.py [--config FILE] (the AT-SPI bus configuration; default
#   /usr/share/defaults/at-spi2/accessibility.conf). DBUS_SESSION_BUS_ADDRESS: the session it serves (set by the
#   activating bus).
# output: rc 0 when the session ended, 1 when the daemon did not start or the name could not be owned.
# sideEffects: one dbus-daemon (dies with this process: parent-death signal and terminate on exit) and a temporary
#   directory holding its socket, removed on exit. The registry the daemon activates finds the bus by
#   AT_SPI_BUS_ADDRESS, set in the daemon's environment.
# END_A11Y_SESSION_BUS
import ctypes
import os
import shutil
import signal
import subprocess
import sys
import tempfile

import gi

gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib  # noqa: E402

DEFAULT_CONF = "/usr/share/defaults/at-spi2/accessibility.conf"
IFACES = """<node>
  <interface name="org.a11y.Bus">
    <method name="GetAddress"><arg type="s" name="address" direction="out"/></method>
  </interface>
  <interface name="org.a11y.Status">
    <property name="IsEnabled" type="b" access="readwrite"/>
    <property name="ScreenReaderEnabled" type="b" access="readwrite"/>
  </interface>
</node>"""


# START_DIE_WITH_PARENT
# purpose: preexec hook of the daemon: the kernel sends it SIGTERM when this process dies, however it dies.
def die_with_parent():
    try:
        ctypes.CDLL(None, use_errno=True).prctl(1, signal.SIGTERM)  # PR_SET_PDEATHSIG
    except (OSError, AttributeError):
        pass
# END_DIE_WITH_PARENT


# START_START_DAEMON
# purpose: Start the accessibility dbus-daemon at a socket in directory d. input: conf path, d. output: (Popen, address)
#   once the daemon listens (it printed its address), or (None, reason).
def start_daemon(conf, d):
    addr = "unix:path=%s/bus" % d
    env = dict(os.environ, AT_SPI_BUS_ADDRESS=addr)
    try:
        p = subprocess.Popen(["dbus-daemon", "--config-file=" + conf, "--address=" + addr, "--nofork", "--print-address"],
                             env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, preexec_fn=die_with_parent)
    except OSError as e:
        return None, "dbus-daemon did not start: %s" % e
    if not p.stdout.readline():
        p.wait()
        return None, "dbus-daemon ended before it listened (rc %s)" % p.returncode
    return p, addr
# END_START_DAEMON


# START_SERVE
# purpose: Own org.a11y.Bus on the session bus and answer it until the session bus closes, the daemon ends or SIGTERM.
# input: the session connection, the daemon, its address. output: rc 0, 1 when the name is not ours.
def serve(conn, daemon, addr):
    loop = GLib.MainLoop()
    status = {"IsEnabled": True, "ScreenReaderEnabled": False}

    def call(_c, _sender, _path, _iface, method, _params, inv):
        if method == "GetAddress":
            inv.return_value(GLib.Variant("(s)", (addr,)))
        else:
            inv.return_dbus_error("org.freedesktop.DBus.Error.UnknownMethod", method)

    def get_prop(_c, _sender, _path, _iface, name):
        return GLib.Variant("b", status[name])

    def set_prop(_c, _sender, _path, _iface, name, value):
        status[name] = bool(value.unpack())
        return True

    for iface in Gio.DBusNodeInfo.new_for_xml(IFACES).interfaces:
        conn.register_object("/org/a11y/bus", iface, call, get_prop, set_prop)
    # objects first, then the name: the call that activated this service is answered as soon as the name is owned
    reply = conn.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                           GLib.Variant("(su)", ("org.a11y.Bus", 4)), GLib.VariantType("(u)"),
                           Gio.DBusCallFlags.NONE, -1, None).unpack()[0]
    if reply != 1:  # 1: primary owner; 4 (DO_NOT_QUEUE) refuses to wait behind another owner
        print("a11y_session_bus: org.a11y.Bus is owned by another process (reply %s)" % reply, file=sys.stderr)
        return 1
    conn.connect("closed", lambda *_a: loop.quit())
    GLib.timeout_add(1000, lambda: daemon.poll() is None or loop.quit())
    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, lambda: loop.quit() or False)
    loop.run()
    return 0
# END_SERVE


# START_MAIN
def main(argv):
    conf = argv[argv.index("--config") + 1] if "--config" in argv[:-1] else DEFAULT_CONF
    d = tempfile.mkdtemp(prefix="a11y-session-")
    daemon = None
    try:
        conn = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        conn.set_exit_on_close(False)
        daemon, addr = start_daemon(conf, d)
        if daemon is None:
            print("a11y_session_bus: %s" % addr, file=sys.stderr)
            return 1
        return serve(conn, daemon, addr)
    finally:
        if daemon is not None and daemon.poll() is None:
            daemon.terminate()
            try:
                daemon.wait(5)
            except subprocess.TimeoutExpired:
                daemon.kill()
        shutil.rmtree(d, ignore_errors=True)
# END_MAIN


if __name__ == "__main__":
    sys.exit(main(sys.argv))
