#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_ANDROID_SCENARIO
# purpose: Drive the logged-in user scenario on a real Android device through
#   the on-screen keyboard and taps (no writes to the app's state), with a
#   second-party peer process on the host, and print one result line.
# input: env ANDROID_SERIAL (device), STAND_HOMESERVER, STAND_ACCOUNTS_FILE,
#   BC_CONSOLE_BIN, SCENARIO_DIR (evidence directory), optional APK_PATH and
#   APK_SHA256 (install first); the accounts file must hold bc_and_phone and
#   bc_and_peer (see scripts/stand_accounts.sh).
# output: `scenario steps=K/N ok[; failed: ...]`; rc 0 only if all steps pass.
#   Evidence per step: uiautomator dump XML (and a screencap attempt; the
#   release build sets FLAG_SECURE, so the PNG is expected to be black) under
#   SCENARIO_DIR.
# sideEffects: adb input/install on the one named device; peer.py children;
#   writes only under SCENARIO_DIR.
# usage: scenario.py
# END_ANDROID_SCENARIO

import hashlib
import json
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import scenario_lib as lib  # noqa: E402

PKG = "im.barechat"


def need(name):
    v = os.environ.get(name, "")
    if not v:
        print("scenario: env %s is not set" % name, file=sys.stderr)
        sys.exit(2)
    return v


class Device:
    def __init__(self, serial, outdir):
        self.serial, self.outdir, self.seq = serial, outdir, 0

    def adb(self, *args, binary=False):
        r = subprocess.run(["adb", "-s", self.serial] + list(args), capture_output=True, timeout=120)
        return r.stdout if binary else r.stdout.decode("utf-8", "replace")

    def keyboard_shown(self):
        return "mInputShown=true" in self.adb("shell", "dumpsys", "input_method")

    def nodes(self):
        for _ in range(3):
            self.adb("shell", "uiautomator", "dump", "/sdcard/scn.xml")
            xml = self.adb("exec-out", "cat", "/sdcard/scn.xml")
            ns = lib.parse_dump(xml)
            if ns:
                self.last_xml = xml
                return ns
            time.sleep(1)
        self.last_xml = ""
        return []

    def evidence(self, label):
        """Save the current dump (and a screencap attempt); returns the dump file name."""
        self.seq += 1
        base = "%02d-%s" % (self.seq, label)
        ns = self.nodes()
        with open(os.path.join(self.outdir, base + ".xml"), "w", encoding="utf-8") as f:
            f.write(self.last_xml)
        png = self.adb("exec-out", "screencap", "-p", binary=True)
        with open(os.path.join(self.outdir, base + ".png"), "wb") as f:
            f.write(png)
        return base + ".xml", ns

    def tap_node(self, node):
        x, y = lib.center(node)
        self.adb("shell", "input", "tap", str(x), str(y))

    def long_press(self, node):
        x, y = lib.center(node)
        self.adb("shell", "input", "swipe", str(x), str(y), str(x), str(y), "900")

    def type_text(self, text):
        self.adb("shell", "input", "text", text.replace(" ", "%s"))

    def clear_field(self, node):
        """Focus a field with a tap and delete its content with the keyboard."""
        self.tap_node(node)
        time.sleep(0.7)
        n = len(node["text"]) + 5
        self.adb("shell", "input", "keyevent", "KEYCODE_MOVE_END")
        self.adb("shell", "input", "keyevent", *(["KEYCODE_DEL"] * n))

    def wait_for(self, pred, secs=15, step=1.5):
        end = time.time() + secs
        ns = []
        while time.time() < end:
            ns = self.nodes()
            if pred(ns):
                return ns
            time.sleep(step)
        return ns


class Runner:
    def __init__(self, dev, peer_env):
        self.dev, self.peer_env = dev, peer_env
        self.results, self.notes = [], []
        self.stamp = time.strftime("%H%M%S")
        self.push_dialogs = 0

    # A failure in one of these makes every later step meaningless, so they are skipped.
    PREREQ = ("login", "accept_invites", "chat_list", "open_chat")

    def peer(self, *args):
        r = subprocess.run([sys.executable, os.path.join(HERE, "peer.py")] + list(args),
                           env=self.peer_env, capture_output=True, text=True, timeout=400)
        return r.returncode == 0, (r.stdout.strip().splitlines() or [""])[-1]

    def record(self, name, ok, dumpname, note=""):
        self.results.append((name, ok))
        print("  step %-22s %s  dump=%s%s" % (name, "ok" if ok else "FAIL", dumpname, ("  " + note) if note else ""),
              file=sys.stderr)

    def step(self, name, fn):
        try:
            ok, dumpname, note = fn()
        except Exception as e:  # a crashing step is a failed step, not a crashed run
            ok, dumpname, note = False, "-", "exception: %s" % str(e)[:80]
        self.record(name, ok, dumpname, note)
        return ok

    # --- helpers on a screen -------------------------------------------------
    def composer(self, ns):
        return lib.of_class(ns, "EditText")[-1]

    def send_composer(self):
        """Press the on-screen send button; fall back to the keyboard's enter key."""
        d = self.dev
        time.sleep(1.5)
        ns = d.nodes()
        btn = lib.find(ns, lib.N_SEND, cls="Button")
        if btn:
            d.tap_node(btn)
            time.sleep(2)
            ns = d.nodes()
            if lib.of_class(ns, "EditText") and lib.of_class(ns, "EditText")[-1]["text"] == "":
                return
            self.notes.append("send button tap left the text in the composer; sent with enter key")
        d.adb("shell", "input", "keyevent", "KEYCODE_ENTER")
        time.sleep(2)

    def compose(self, text, replace_existing=False):
        d = self.dev
        ns = d.nodes()
        field = self.composer(ns)
        if replace_existing:
            d.clear_field(field)
        else:
            d.tap_node(field)
            time.sleep(0.7)
        d.type_text(text)
        self.send_composer()

    def message_node(self, ns, text):
        cands = [n for n in ns if n["cls"] == "Button" and text in n["desc"] and lib.visible(n)
                 and n["bounds"][3] - n["bounds"][1] > 40]
        return cands[-1] if cands else None

    def hide_keyboard(self):
        """Deliberately does nothing: the escape key on this app also leaves the chat, and
        every action used here works with the keyboard up. Kept so call sites read clearly."""
        time.sleep(0.5)

    def open_menu_for(self, text):
        d = self.dev
        self.hide_keyboard()
        ns = d.nodes()
        node = self.message_node(ns, text)
        if not node:
            return None
        d.long_press(node)
        time.sleep(1.5)
        return d.nodes()

    def menu_item(self, needles, max_swipes=6):
        d = self.dev
        for _ in range(max_swipes + 1):
            ns = d.nodes()
            n = lib.find(ns, needles, cls="Button")
            if n:
                return n
            d.adb("shell", "input", "swipe", "200", "700", "200", "250", "300")
            time.sleep(0.8)
        return None

    def open_room(self, room_name):
        """Get to the chat list (back out of whatever is open), then open the room by its title."""
        d = self.dev
        for _ in range(5):
            ns = d.nodes()
            if lib.is_chat_list(ns):
                break
            back = lib.find(ns, lib.N_BACK + ["Назад", "Back"], cls="Button")
            if back:
                d.tap_node(back)
            else:
                d.adb("shell", "input", "keyevent", "KEYCODE_BACK")
            time.sleep(2)
        for _ in range(8):
            ns = d.nodes()
            n = lib.find(ns, room_name, cls="Button")
            if n and lib.is_chat_list(ns):
                d.tap_node(n)
                time.sleep(3)
                return d.nodes()
            d.adb("shell", "input", "swipe", "200", "700", "200", "250", "300")
            time.sleep(0.8)
        return d.nodes()

    # --- steps ---------------------------------------------------------------
    def s_login(self):
        d = self.dev
        user = lib.full_name(os.environ["SCENARIO_PHONE"])
        pw = lib.password(os.environ["SCENARIO_PHONE"])
        d.adb("shell", "am", "force-stop", PKG)
        d.adb("shell", "monkey", "-p", PKG, "-c", "android.intent.category.LAUNCHER", "1")
        ns = d.wait_for(lib.is_login_screen, 25)
        if not lib.is_login_screen(ns):
            name, _ = d.evidence("login-screen-missing")
            return False, name, "login screen not shown"
        d.evidence("login-screen")
        edits = lib.of_class(ns, "EditText")
        if len(edits) >= 3:
            d.clear_field(edits[0])
            d.type_text(need("STAND_HOMESERVER"))
            ns = d.nodes()
        edits = lib.of_class(ns, "EditText")
        d.clear_field(edits[-2])
        d.type_text(user)
        ns = d.nodes()
        edits = lib.of_class(ns, "EditText")
        d.clear_field(edits[-1])
        d.type_text(pw)
        if d.keyboard_shown():
            d.adb("shell", "input", "keyevent", "111")
            time.sleep(1)
        ns = d.nodes()
        btn = [n for n in ns if n["cls"] == "Button" and n["desc"] in ("Войти", "Sign in", "Log in", "Login")][0]
        d.tap_node(btn)
        # Walk through whatever follows sign-in until the chat list shows.
        end = time.time() + 60
        dumpname = "-"
        while time.time() < end:
            ns = d.nodes()
            if lib.allow_dialog(ns):
                dumpname, _ = d.evidence("push-permission-dialog")
                self.push_dialogs += 1
                d.tap_node(lib.find(ns, lib.N_ALLOW, cls="Button"))
            elif lib.push_unavailable_dialog(ns):
                dumpname, _ = d.evidence("push-unavailable-dialog")
                ok = lib.find(ns, lib.N_OK, cls="Button")
                if ok:
                    d.tap_node(ok)
            elif lib.is_chat_list(ns):
                break
            time.sleep(2)
        name, ns = d.evidence("after-login")
        return lib.is_chat_list(ns), name, ""

    def s_accept_invites(self):
        d = self.dev
        time.sleep(4)
        ns = d.nodes()
        chip = lib.find(ns, lib.N_INVITES_CHIP, cls="Button")
        if not chip:
            name, _ = d.evidence("invites-no-chip")
            return False, name, "no pending-invites filter"
        d.tap_node(chip)
        time.sleep(2)
        accepted = 0
        for _ in range(30):
            ns = d.nodes()
            acc_btn = lib.find(ns, lib.N_ACCEPT, cls="Button")
            if acc_btn:
                d.tap_node(acc_btn)
                accepted += 1
                time.sleep(3)
                if accepted == 2:
                    break
                continue
            d.adb("shell", "input", "swipe", "200", "700", "200", "250", "300")
            time.sleep(2.5)
        name, ns = d.evidence("invites-accepted")
        # Turn the filter off again with the "clear filters" button so the full list shows.
        for _ in range(5):
            ns = d.nodes()
            clear = lib.find(ns, lib.N_CLEAR, cls="Button")
            if clear:
                d.tap_node(clear)
                time.sleep(2)
                break
            d.adb("shell", "input", "swipe", "200", "300", "200", "800", "300")
            time.sleep(1)
        return accepted == 2, name, "accepted %d invite(s)" % accepted

    def s_chat_list(self):
        d = self.dev
        time.sleep(4)
        ns = d.nodes()
        for _ in range(8):
            if lib.find(ns, self.rooms["names"]["plain"], cls="Button") and lib.find(ns, self.rooms["names"]["enc"], cls="Button"):
                break
            d.adb("shell", "input", "swipe", "200", "700", "200", "250", "300")
            time.sleep(0.8)
            ns = d.nodes()
        name, ns = d.evidence("chat-list")
        ok = lib.is_chat_list(ns) and lib.find(ns, self.rooms["names"]["plain"], cls="Button") is not None \
            and lib.find(ns, self.rooms["names"]["enc"], cls="Button") is not None
        return ok, name, ""

    def s_open_chat(self):
        ns = self.open_room(self.rooms["names"]["plain"])
        name, ns = self.dev.evidence("open-plain-chat")
        return lib.is_room_open(ns) and lib.find(ns, self.rooms["names"]["plain"]) is not None, name, ""

    def s_send_plain(self):
        self.compose("ping %s" % self.stamp)
        name, ns = self.dev.evidence("sent-plain")
        shown = lib.message_visible(ns, "ping %s" % self.stamp)
        ok, line = self.peer("wait", "plain", os.environ["SCENARIO_PHONE"], "ping %s" % self.stamp, "90")
        return shown and ok, name, line

    def s_receive_plain(self):
        ok, line = self.peer("reply", "plain", "peer-reply %s" % self.stamp)
        ns = self.dev.wait_for(lambda n: lib.message_visible(n, "peer-reply %s" % self.stamp), 45)
        name, ns = self.dev.evidence("peer-reply-plain")
        return ok and lib.message_visible(ns, "peer-reply %s" % self.stamp), name, line

    def s_reaction(self):
        d = self.dev
        ns = self.open_menu_for("peer-reply %s" % self.stamp)
        if ns is None:
            name, _ = d.evidence("reaction-no-message")
            return False, name, "message to react to not found"
        thumb = [n for n in ns if n["cls"] == "Button" and lib.THUMBS_UP in n["desc"]]
        if not thumb:
            name, _ = d.evidence("reaction-no-menu")
            return False, name, "no quick reaction in menu"
        d.tap_node(thumb[0])
        time.sleep(2.5)
        name, ns = d.evidence("reaction")
        return lib.reaction_visible(ns, lib.THUMBS_UP), name, ""

    def s_edit(self, old, new, label):
        d = self.dev
        ns = self.open_menu_for(old)
        if ns is None:
            name, _ = d.evidence(label + "-no-message")
            return False, name, "message to edit not found"
        item = self.menu_item(lib.N_EDIT)
        if not item:
            name, _ = d.evidence(label + "-no-edit-item")
            return False, name, "no edit item in message menu"
        d.tap_node(item)
        time.sleep(1.5)
        ns = d.nodes()
        in_mode = lib.edit_mode(ns, old)
        d.evidence(label + "-editing")
        self.compose(new, replace_existing=True)
        self.hide_keyboard()
        name, ns = d.evidence(label + "-done")
        ok = in_mode and lib.message_visible(ns, new) and lib.message_count(ns, old) == 0
        return ok, name, "" if in_mode else "edit mode not shown"

    def s_open_enc(self):
        ns = self.open_room(self.rooms["names"]["enc"])
        name, ns = self.dev.evidence("open-enc-chat")
        return lib.is_room_open(ns) and lib.find(ns, self.rooms["names"]["enc"]) is not None, name, ""

    def s_send_enc(self):
        self.compose("secret %s" % self.stamp)
        self.hide_keyboard()
        name, ns = self.dev.evidence("sent-enc")
        return lib.encrypted_message_visible(ns, "secret %s" % self.stamp), name, ""

    def s_edit_1(self):
        return self.s_edit("secret %s" % self.stamp, "edit1 %s" % self.stamp, "edit1")

    def s_edit_2(self):
        ok, name, note = self.s_edit("edit1 %s" % self.stamp, "edit2 %s" % self.stamp, "edit2")
        pok, line = self.peer("wait", "enc", os.environ["SCENARIO_PHONE"], "edit2 %s" % self.stamp, "90")
        return ok and pok, name, line

    def s_reply(self):
        d = self.dev
        ok, line = self.peer("reply", "enc", "peer-enc %s" % self.stamp)
        d.wait_for(lambda n: lib.message_visible(n, "peer-enc %s" % self.stamp), 45)
        ns = self.open_menu_for("peer-enc %s" % self.stamp)
        if ns is None:
            name, _ = d.evidence("reply-no-message")
            return False, name, "message to reply to not found"
        item = self.menu_item(lib.N_REPLY)
        if not item:
            name, _ = d.evidence("reply-no-item")
            return False, name, "no reply item"
        d.tap_node(item)
        time.sleep(1.5)
        ns = d.nodes()
        in_mode = lib.reply_mode(ns, "peer-enc %s" % self.stamp)
        d.evidence("reply-composing")
        self.compose("my-reply %s" % self.stamp)
        self.hide_keyboard()
        name, ns = d.evidence("reply-sent")
        return in_mode and lib.message_visible(ns, "my-reply %s" % self.stamp), name, ""

    def s_e2ee_out(self):
        ok, line = self.peer("wait", "enc", os.environ["SCENARIO_PHONE"], "my-reply %s" % self.stamp, "90")
        name, _ = self.dev.evidence("e2ee-out")
        return ok, name, line

    def s_e2ee_in(self):
        d = self.dev
        ok, line = self.peer("reply", "enc", "peer-enc2 %s" % self.stamp)
        ns = d.wait_for(lambda n: lib.message_visible(n, "peer-enc2 %s" % self.stamp), 45)
        name, ns = d.evidence("e2ee-in")
        return ok and lib.encrypted_message_visible(ns, "peer-enc2 %s" % self.stamp), name, line

    def s_settings(self):
        d = self.dev
        self.hide_keyboard()
        ns = d.nodes()
        d.tap_node(lib.find(ns, lib.N_BACK))
        time.sleep(2)
        ns = d.nodes()
        more = lib.find(ns, lib.N_MORE, cls="Button")
        d.tap_node(more)
        time.sleep(1.5)
        ns = d.nodes()
        item = lib.find(ns, lib.N_SETTINGS, cls="Button")
        if not item:
            name, _ = d.evidence("settings-no-menu-item")
            return False, name, "no settings item in menu"
        d.tap_node(item)
        time.sleep(2.5)
        name, ns = d.evidence("settings")
        return lib.settings_visible(ns, "@" + lib.full_name(os.environ["SCENARIO_PHONE"])), name, ""

    def s_relaunch(self):
        d = self.dev
        d.adb("shell", "am", "force-stop", PKG)
        time.sleep(1)
        d.adb("shell", "monkey", "-p", PKG, "-c", "android.intent.category.LAUNCHER", "1")
        end = time.time() + 40
        ns = []
        seen_dialog = False
        while time.time() < end:
            ns = d.nodes()
            if lib.allow_dialog(ns) or lib.push_unavailable_dialog(ns):
                seen_dialog = True
            if lib.is_chat_list(ns) or lib.is_login_screen(ns):
                break
            time.sleep(2)
        name, ns = d.evidence("after-relaunch")
        kept = lib.is_chat_list(ns) and not lib.is_login_screen(ns)
        return kept and not seen_dialog, name, "push dialog shown again" if seen_dialog else ""

    def s_push_once(self):
        name = "-"
        return self.push_dialogs == 1, name, "permission dialog seen %d time(s) during the run" % self.push_dialogs

    def run(self):
        peer_ok, line = self.peer("setup")
        if not peer_ok:
            print("  peer setup failed: %s" % line, file=sys.stderr)
            self.results.append(("peer_setup", False))
            return
        self.rooms = json.load(open(os.path.join(self.peer_env["SCENARIO_DIR"], "rooms.json")))
        blocked = ""
        for name, fn in (
            ("login", self.s_login),
            ("accept_invites", self.s_accept_invites),
            ("chat_list", self.s_chat_list),
            ("open_chat", self.s_open_chat),
            ("send_plain", self.s_send_plain),
            ("receive_plain", self.s_receive_plain),
            ("reaction", self.s_reaction),
            ("open_encrypted_chat", self.s_open_enc),
            ("send_encrypted", self.s_send_enc),
            ("edit_1_encrypted", self.s_edit_1),
            ("edit_2_encrypted", self.s_edit_2),
            ("reply", self.s_reply),
            ("e2ee_phone_to_peer", self.s_e2ee_out),
            ("e2ee_peer_to_phone", self.s_e2ee_in),
            ("settings", self.s_settings),
            ("relaunch_session_kept", self.s_relaunch),
            ("push_dialog_once", self.s_push_once),
        ):
            if blocked:
                self.results.append((name, False))
                print("  step %-22s FAIL  dump=-  skipped: prerequisite %s failed" % (name, blocked),
                      file=sys.stderr)
                continue
            if not self.step(name, fn) and name in self.PREREQ:
                blocked = name


def install(dev):
    apk, want = os.environ.get("APK_PATH", ""), os.environ.get("APK_SHA256", "")
    if not apk:
        return True
    got = hashlib.sha256(open(apk, "rb").read()).hexdigest()
    if want and got != want:
        print("scenario: apk sha256 mismatch", file=sys.stderr)
        return False
    dev.adb("uninstall", PKG)
    dev.adb("install", apk)
    path = dev.adb("shell", "pm", "path", PKG).strip().replace("package:", "")
    on_dev = dev.adb("shell", "sha256sum", path).split()[0] if path else ""
    print("  provenance: installed apk sha256=%s matches=%s" % (on_dev, on_dev == got), file=sys.stderr)
    return on_dev == got


def main():
    outdir = need("SCENARIO_DIR")
    os.makedirs(outdir, exist_ok=True)
    os.chmod(outdir, 0o700)
    dev = Device(need("ANDROID_SERIAL"), outdir)
    if not install(dev):
        print("scenario steps=0/1 ok; failed: install_provenance")
        return 1
    rid = time.strftime("%H%M%S")
    need("STAND_HOMESERVER"); need("STAND_ACCOUNTS_FILE")
    ok, failed = lib.ensure(["phone" + rid, "peer" + rid])
    if failed:
        print("scenario steps=0/1 ok; failed: accounts")
        return 1
    os.environ["SCENARIO_PHONE"], os.environ["SCENARIO_PEER"] = "phone" + rid, "peer" + rid
    env = dict(os.environ)
    r = Runner(dev, env)
    r.run()
    for n in r.notes:
        print("  note: " + n, file=sys.stderr)
    print(lib.summary(r.results))
    return 0 if all(ok for _, ok in r.results) else 1


if __name__ == "__main__":
    sys.exit(main())
