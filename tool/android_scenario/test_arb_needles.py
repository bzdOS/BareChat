# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_ARB_NEEDLES
# purpose: The scenario finds the app's own UI text through the app's arb files (ru and en), never through a
#   hand-typed literal; and a failed peer/console call names its measured cause in the step reason.
# input: none (inline dumps and fake runners; no device, no network).
# output: unittest/pytest result.
# sideEffects: none.
# END_TEST_ARB_NEEDLES

import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import media_fixtures as mf  # noqa: E402
import scenario_lib as lib  # noqa: E402


def dump(*nodes):
    body = "".join(
        '<node class="android.widget.%s" text="%s" content-desc="%s" resource-id="" bounds="%s" '
        'focused="false" checked="false"/>' % n for n in nodes)
    return lib.parse_dump('<?xml version="1.0"?><hierarchy rotation="0">%s</hierarchy>' % body)


B = "[0,0][100,100]"


class OkButton(unittest.TestCase):
    def test_cyrillic_ok_as_desc(self):
        self.assertIsNotNone(mf._ok_button(dump(("Button", "", "Ок", B))))  # Cyrillic О, к

    def test_latin_ok_as_text(self):
        self.assertIsNotNone(mf._ok_button(dump(("Button", "Ok", "", B))))

    def test_cancel_is_not_ok(self):
        self.assertIsNone(mf._ok_button(dump(("Button", "", "Отмена", B), ("Button", "Cancel", "", B))))

    def test_latin_lookalike_of_ru_is_not_the_ru_label(self):
        # "Ok" typed with Latin O and k is the en label; "Oк" (Latin O + Cyrillic к) is neither
        self.assertIsNone(mf._ok_button(dump(("Button", "", "Oк", B))))


class OtherNeedles(unittest.TestCase):
    def test_send_ru_and_en(self):
        self.assertIsNotNone(lib.find(dump(("Button", "", "Отправить", B)), lib.N_SEND, cls="Button"))
        self.assertIsNotNone(lib.find(dump(("Button", "", "Send", B)), lib.N_SEND, cls="Button"))

    def test_decline_ru_and_en(self):
        self.assertIsNotNone(lib.find(dump(("Button", "Отклонить", "", B)), lib.N_DECLINE, cls="Button"))
        self.assertIsNotNone(lib.find(dump(("Button", "Decline", "", B)), lib.N_DECLINE, cls="Button"))

    def test_invite_badge_matches_lowercased_text(self):
        for word in ("ПРИГЛАШЕНИЕ", "INVITATION"):
            ns = dump(("Button", "bc_room&#10;" + word, "", B))
            self.assertEqual(lib.invite_rows(ns), 1, word)

    def test_chat_list_header_both_locales(self):
        for t in ("Чаты (3)", "Chats (3)"):
            self.assertIsNotNone(lib.find(dump(("View", t, "", B)), lib.N_CHAT_LIST), t)

    def test_needles_equal_arb_values(self):
        self.assertEqual(lib.N_OK, lib.arb_strings(["ok"]))
        self.assertEqual(lib.N_SEND, lib.arb_strings(["send"]))
        self.assertIn("Ок", lib.N_OK)


class FakeR:
    def __init__(self, out, rc=1, err="", env=None):
        self.out, self.peer_last, self.peer_env = out, (rc, err), env or {}
        self.calls = []

    def peer_full(self, *a, **kw):
        self.calls.append(a)
        return False, self.out


class PeerCause(unittest.TestCase):
    PW = "hunter2-secret"

    def test_redact_failure_names_the_json_error(self):
        out = json.dumps({"ok": False, "error": "M_FORBIDDEN no power"})
        r = FakeR(out)
        why = mf._cause(r, out)
        self.assertEqual(why, "rc=1: M_FORBIDDEN no power")

    def test_stderr_when_no_json(self):
        r = FakeR("", 2, "boot\nconnection refused\n")
        self.assertEqual(mf._cause(r, ""), "rc=2: connection refused")

    def test_password_and_token_cut(self):
        out = json.dumps({"error": "login %s failed token syt_abc_DEF123 syd_xyz" % self.PW})
        why = mf._cause(FakeR(out, env={"BC_PASSWORD": self.PW}), out)
        self.assertNotIn(self.PW, why)
        self.assertNotIn("syt_abc", why)
        self.assertNotIn("syd_xyz", why)
        self.assertIn("<secret>", why)
        self.assertIn("<T>", why)

    def test_cut_to_200(self):
        why = lib.peer_cause(1, json.dumps({"error": "x" * 500}), "")
        self.assertEqual(len(why), len("rc=1: ") + 200)

    def test_peer_send_failure_carries_cause(self):
        out = json.dumps({"ok": False, "error": "upload 413"})
        ok, j = mf._peer_send(FakeR(out), "enc", {"path": "/p", "cons_kind": "file", "mime": "x/y"})
        self.assertFalse(ok)
        self.assertEqual(j["error"], "rc=1: upload 413")

    def test_step_redact_reason_names_cause(self):
        r = FakeR(json.dumps({"error": "M_FORBIDDEN"}))
        ok, out = r.peer_full("redactev", "enc", "$e")
        self.assertIn("M_FORBIDDEN", "peer could not redact the image event: %s" % mf._cause(r, out))

    def test_json_without_error_describes_the_json(self):
        out = json.dumps({"ok": False, "queued": True, "local_id": "txn9"})
        why = lib.peer_cause(1, out, "2026-12-08T11:17:18.6Z  WARN x: backup\n")
        self.assertEqual(why, "rc=1: queued ok=False local_id=txn9")

    def test_stderr_ansi_warn_then_panic_gives_panic(self):
        w = "\x1b[2m2026-12-08T11:17:18.624965Z\x1b[0m \x1b[33m WARN\x1b[0m m: no backup key\n"
        why = lib.peer_cause(101, "", w + "thread 'main' panicked at src/x.rs:1:2:\n")
        self.assertEqual(why, "rc=101: thread 'main' panicked at src/x.rs:1:2:")

    def test_stderr_only_warn_and_one_error_gives_error_plain(self):
        w = "\x1b[2m2026-12-08T11:17:18.624965Z\x1b[0m \x1b[33m WARN\x1b[0m m: a\n"
        e = "\x1b[2m2026-12-08T11:17:19.1Z\x1b[0m \x1b[31mERROR\x1b[0m m: boom\n"
        why = lib.peer_cause(1, "", w + e + w)
        self.assertNotIn("\x1b", why)
        self.assertIn("ERROR m: boom", why)
        self.assertNotIn("WARN", why)


if __name__ == "__main__":
    unittest.main()
