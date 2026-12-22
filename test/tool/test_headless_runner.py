# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
import glob
import json
import os
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(ROOT, "tool", "scenario"))
import headless_runner as hr  # noqa: E402

GEN = os.environ.get("SCENARIO_DIR", os.path.join(ROOT, "tool", "scenario", "generated"))
FILES = sorted(glob.glob(os.path.join(GEN, "*.g.tsv")))
CHAT = [f for f in FILES if os.path.basename(f).startswith("chat-open-toolbar.linux")][0]


class HeadlessRunner(unittest.TestCase):
    def test_generated_files_exist(self):
        self.assertTrue(FILES)

    def test_every_modelled_scenario_has_a_table(self):
        names = {os.path.basename(f).split(".")[0] for f in FILES}
        self.assertEqual(sorted(hr.MODEL_SCENARIOS - names), [])

    def test_wired_steps_pass_on_model(self):
        for f in filter(hr.is_modelled, FILES):
            rows = [r for r in hr.load(f) if r["wired"] == "yes"]
            for step, res, why in hr.run_scenario(hr.model_for(rows), rows):
                self.assertEqual(res, hr.PASS, "%s %s %s" % (f, step, why))

    def test_unwired_reported_not_passed(self):
        # generated scenarios are all wired now: build one with an unwired step
        rows = hr.load(CHAT)
        header = "\t".join(rows[0].keys())
        rows[1]["wired"] = "no"
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "x.g.tsv")
            with open(path, "w", encoding="utf-8") as fh:
                fh.write(header + "\n")
                for r in rows:
                    fh.write("\t".join("-" if v is None else v for v in r.values()) + "\n")
            res = hr.run_scenario(hr.default_model(), hr.load(path))
            self.assertIn(hr.UNWIRED, [r[1] for r in res])
            self.assertEqual(hr.main([path]), 1)
            self.assertEqual(hr.main(["--allow-unwired", path]), 0)

    def test_unknown_action_fails_not_passes(self):
        row = dict(step="x", action="swipe", **{"semantics-id": "chat.message-list"}, wired="yes")
        self.assertEqual(hr.run_step(hr.default_model(), row)[0], hr.FAIL)

    def test_tap_absent_element_fails(self):
        row = dict(step="x", action="tap", **{"semantics-id": "login.sign-in"}, wired="yes")
        self.assertEqual(hr.run_step(hr.default_model(), row)[0], hr.FAIL)

    def test_wrong_expected_text_fails(self):
        rows = hr.load(os.path.join(GEN, "login.headless.g.tsv"))
        rows = [r for r in rows if r["step"] != "tap-sign-in"]
        res = hr.run_scenario(hr.model_for(rows), rows)
        res = {step: result for step, result, _ in res}
        self.assertEqual(res["expect-wrong-password"], hr.FAIL)  # no sign-in tap: no error shown

    def test_open_room_needs_tap(self):
        rows = hr.load(os.path.join(GEN, "open-room.headless.g.tsv"))
        d = hr.model_for(rows)  # chat-list start, chosen from the full scenario
        rows = [r for r in rows if r["step"] != "tap-room-row"]
        res = hr.run_scenario(d, rows)
        self.assertEqual([r[1] for r in res], [hr.FAIL, hr.FAIL])

    def test_open_room_wrong_message_fails(self):
        rows = hr.load(os.path.join(GEN, "open-room.headless.g.tsv"))
        d = hr.model_for(rows)
        d.stub_message = "something else"
        self.assertEqual(hr.run_scenario(d, rows)[-1][1], hr.FAIL)

    def test_send_message_passes_on_model(self):
        rows = hr.load(os.path.join(GEN, "send-message.headless.g.tsv"))
        res = hr.run_scenario(hr.model_for(rows), rows)
        self.assertEqual([r[1] for r in res], [hr.PASS] * len(rows), res)

    def test_send_message_needs_send_tap(self):
        rows = hr.load(os.path.join(GEN, "send-message.headless.g.tsv"))
        rows = [r for r in rows if r["step"] != "tap-send"]
        res = hr.run_scenario(hr.model_for(rows), rows)
        self.assertEqual(res[-1][1], hr.FAIL)  # typed but never sent: no bubble

    def test_send_message_needs_entered_text(self):
        rows = hr.load(os.path.join(GEN, "send-message.headless.g.tsv"))
        rows = [r for r in rows if r["step"] != "enter-message"]
        res = hr.run_scenario(hr.model_for(rows), rows)
        self.assertEqual(res[-1][1], hr.FAIL)  # empty composer sends nothing

    def test_enter_text_before_room_open_fails(self):
        rows = hr.load(os.path.join(GEN, "send-message.headless.g.tsv"))
        res = hr.run_scenario(hr.model_for(rows), [r for r in rows if r["step"] == "enter-message"])
        self.assertEqual(res[0][1], hr.FAIL)  # no composer on the chat list

    def test_extra_columns_tolerated(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "x.g.tsv")
            with open(path, "w", encoding="utf-8") as fh:
                fh.write("step\taction\tsemantics-id\tvalue\tby\twired\n")
                fh.write("e\tenter-text\tlogin.username\talice\t-\tyes\n")
            rows = hr.load(path)
            self.assertEqual(hr.run_scenario(hr.model_for(rows), rows)[0][1], hr.PASS)

    # falsification: the checker must fail on a real defect
    def test_placeholder_preview_fails(self):
        d = hr.default_model()
        d.el["chatlist.room-preview"] = {"text": "No messages yet"}
        rows = [r for r in hr.load(CHAT) if r["wired"] == "yes"]
        self.assertIn(hr.FAIL, [r[1] for r in hr.run_scenario(d, rows)])

    def test_missing_element_fails(self):
        d = hr.default_model()
        del d.el["chat.message-bubble"]
        rows = [r for r in hr.load(CHAT) if r["wired"] == "yes"]
        self.assertIn(hr.FAIL, [r[1] for r in hr.run_scenario(d, rows)])

    def test_rect_inside(self):
        self.assertTrue(hr._inside((1, 1, 2, 2), (0, 0, 10, 10)))
        self.assertFalse(hr._inside((9, 1, 5, 2), (0, 0, 10, 10)))


class ConsoleSendMediaWhy(unittest.TestCase):
    """The sendMedia miss must name what the timeline actually returned:
    a cached answer and an undecryptable event are not an absent file."""

    def _driver(self, timeline):
        class R:
            returncode = 0
            stderr = ""

            def __init__(self, out):
                self.stdout = out

        def run(argv, **kw):
            self.assertEqual(argv[1], "timeline", argv)
            return R(json.dumps(timeline) + "\n")

        d = hr.ConsoleDriver(env={"BC_CONSOLE_BIN": "x", "WL_USER_A": "alice"}, run=run)
        d._accounts = {"alice": ("alice", "pw")}
        d._user = "alice"
        d.room_id = "!r:hs"
        d._files = [("voice.ogg", 2048, "sha")]
        return d

    def test_why_names_from_cache_utd_reason_and_seen_events(self):
        d = self._driver({"ok": True, "op": "timeline", "fromCache": True, "events": [
            {"type": "m.text", "event_id": "$a", "body": "hi"},
            {"type": "m.room.encrypted", "event_id": "$b", "utd_reason": "missing_session"},
        ]})
        ok = d.do("expect-backend-call", "backend.call",
                  {"value": "sendMedia:voice.ogg|2048|sha"})
        self.assertFalse(ok)
        self.assertIn("fromCache=True", d.why)
        self.assertIn("m.text", d.why)
        self.assertIn("missing_session", d.why)

    def test_why_names_media_name_and_size_when_present(self):
        d = self._driver({"ok": True, "op": "timeline", "events": [
            {"type": "m.audio", "event_id": "$a", "name": "other.ogg", "size": 99},
        ]})
        self.assertFalse(d.do("expect-backend-call", "backend.call",
                              {"value": "sendMedia:voice.ogg|2048|sha"}))
        self.assertIn("fromCache=False", d.why)
        self.assertIn("name='other.ogg'", d.why)
        self.assertIn("size=99", d.why)


if __name__ == "__main__":
    unittest.main()
