# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_DELETE_MESSAGE
# purpose: Offline tests of the delete-message step decisions on synthetic screens
#   and peer events: label shown and text gone, text still there, label missing,
#   peer not redacted, latency over the limit, arb strings in both locales.
# input: none. output: unittest/pytest result. sideEffects: reads the arb files.
# END_TEST_DELETE_MESSAGE

import os
import sys
import unittest
import unittest.mock
from xml.sax.saxutils import quoteattr

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario_lib as lib  # noqa: E402

TEXT = "delete-me 120000"
MARKERS = lib.arb_strings(lib.DELETED_OWN_KEYS)
LIVE = "Вы\n" + TEXT + "\nЗашифровано\nОтправлено 17 нояб., 15:21\nДоставлено"
GONE_RU = "Вы\n(удалено)\nСообщение удалено\nЗашифровано\nОтправлено 17 нояб., 15:27"
GONE_EN = "You\n(redacted)\nMessage removed\nEncrypted\nSent 17 Nov, 15:27"
PEER = "peer-enc 1\nЗашифровано\nПолучено 17 нояб., 15:22"


def rid(sem_id):
    return "im.barechat:id/" + sem_id


# A frame entry is a desc, or a (desc, semantics id) tuple that also carries a resource-id.
MENU = ("Удалить", lib.DELETE_MENU_ID)
CONFIRM = ("Удалить", lib.DELETE_CONFIRM_ID)


def dump(*descs):
    rows = []
    for i, d in enumerate(descs):
        d, sid = d if isinstance(d, tuple) else (d, "")
        rows.append('<node class="android.widget.Button" text="" content-desc=%s resource-id=%s bounds="[0,%d][400,%d]"/>'
                    % (quoteattr(d), quoteattr(rid(sid) if sid else ""), 100 + i * 100, 190 + i * 100))
    return lib.parse_dump("<hierarchy>" + "".join(rows) + "</hierarchy>")


def ev(sender, redacted):
    return {"sender": sender, "type": "m.room.encrypted",
            "unsigned": {"redacted_because": {"type": "m.room.redaction"}} if redacted else {}}


class DeleteState(unittest.TestCase):
    def test_label_shown_text_gone_ru(self):
        self.assertTrue(lib.own_deleted_state(dump(PEER, GONE_RU), TEXT, MARKERS, 0)[0])

    def test_label_shown_text_gone_en(self):
        self.assertTrue(lib.own_deleted_state(dump(PEER, GONE_EN), TEXT, MARKERS, 0)[0])

    def test_text_still_there(self):
        ok, why = lib.own_deleted_state(dump(PEER, LIVE, GONE_RU), TEXT, MARKERS, 0)
        self.assertFalse(ok)
        self.assertIn("still shown", why)

    def test_label_missing(self):
        ok, why = lib.own_deleted_state(dump(PEER), TEXT, MARKERS, 0)
        self.assertFalse(ok)
        self.assertIn("no new bubble", why)

    def test_label_on_peer_bubble_is_not_own(self):
        self.assertFalse(lib.own_deleted_state(dump("peer\n(удалено)\nСообщение удалено"), TEXT, MARKERS, 1)[0])

    def test_real_dump(self):
        real = lib.parse_dump(open(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                "testdata", "delete-message-real.xml"), encoding="utf-8").read())
        self.assertTrue(lib.own_deleted_state(real, TEXT, MARKERS, 0)[0])
        self.assertFalse(lib.own_deleted_state(real + dump(LIVE), TEXT, MARKERS, 0)[0])
        self.assertFalse(lib.own_deleted_state(real, TEXT, MARKERS, 1)[0])
        self.assertFalse(lib.own_deleted_state(dump(PEER), TEXT, MARKERS, 0)[0])

    def test_arb_strings_both_locales(self):
        self.assertIn("Сообщение удалено", MARKERS)
        self.assertIn("Message removed", MARKERS)
        self.assertEqual(lib.DELETE_MENU_ID, "chat.chat-menu-delete")
        self.assertEqual(lib.DELETE_CONFIRM_ID, "chat.chat-delete-confirm")


class PeerSide(unittest.TestCase):
    def test_count_and_decision(self):
        chunk = [ev("@phone:x", True), ev("@phone:x", False), ev("@peer:x", True)]
        self.assertEqual(lib.redacted_from(chunk, "phone"), 1)
        self.assertEqual(lib.parse_redacted_line("peer redacted ok room=enc redacted_from_sender=3"), 3)
        self.assertIsNone(lib.parse_redacted_line("peer redacted FAIL"))
        self.assertTrue(lib.peer_saw_redaction(1, 2))
        self.assertFalse(lib.peer_saw_redaction(2, 2))
        self.assertFalse(lib.peer_saw_redaction(None, 2))
        self.assertFalse(lib.peer_saw_redaction(1, None))


class Verdict(unittest.TestCase):
    def test_ok(self):
        ok, note = lib.delete_verdict(True, "", True, 3000, 10000)
        self.assertTrue(ok)
        self.assertIn("after 3000 ms (limit 10000 ms)", note)

    def test_peer_not_redacted_fails(self):
        ok, note = lib.delete_verdict(True, "", False, 3000, 10000)
        self.assertFalse(ok)
        self.assertIn("peer does not see", note)

    def test_screen_fails(self):
        ok, note = lib.delete_verdict(False, "original text still shown", True, 3000, 10000)
        self.assertFalse(ok)
        self.assertIn("original text still shown", note)

    def test_latency_over_limit_fails(self):
        ok, note = lib.delete_verdict(True, "", True, 12000, 10000)
        self.assertFalse(ok)
        self.assertIn("not shown within 10000 ms, shown late after 12000 ms", note)

    def test_never_seen_fails(self):
        ok, note = lib.delete_verdict(False, "no own bubble with the deleted label", True, None, 10000)
        self.assertFalse(ok)
        self.assertIn("not seen later either", note)
        self.assertIn("loss: not seen within 10000 ms", note)

    def test_limit_env(self):
        self.assertEqual(lib.latency_limit_ms({"SCENARIO_DELETE_SHOW_LIMIT_MS": "500"},
                                              "SCENARIO_DELETE_SHOW_LIMIT_MS", 10000), 500)

    def test_first_poll_over_limit_is_inconclusive(self):
        ok, note = lib.delete_verdict(True, "", True, 19331, 10000, first_pass=True, load="5.97")
        self.assertFalse(ok)
        self.assertIn("already shown at the first poll", note)
        self.assertIn("dump overhead, not app latency", note)
        self.assertNotIn("not shown within 10000 ms", note)

    def test_inconclusive_needs_first_poll_over_limit(self):
        self.assertFalse(lib.latency_inconclusive(False, 19331, 10000))
        self.assertFalse(lib.latency_inconclusive(True, 9000, 10000))
        self.assertFalse(lib.latency_inconclusive(True, None, 10000))
        self.assertTrue(lib.latency_inconclusive(True, 19331, 10000))

    def test_inconclusive_note_words_numbers(self):
        note = lib.inconclusive_note(19331, 10000, "deleted message label on the phone", "5.97")
        self.assertIn("19331 ms", note)
        self.assertIn("host load 5.97", note)


if __name__ == "__main__":
    unittest.main()


# Live run of 08.12: a text needle ("delete" from the en arb) hit the message bubble "delete-me ..."
# first in document order. The delete targets are picked by Semantics id, never by text.
class MenuNeedle(unittest.TestCase):
    def pick(self, sem_id, *descs):
        n = lib.node_by_id(dump(*descs), sem_id)
        return n["desc"] if n else None

    def test_menu_found_by_id_not_for_me(self):
        self.assertEqual(self.pick(lib.DELETE_MENU_ID, "Удалить у меня", "Ответить", MENU), "Удалить")

    def test_for_me_without_id_is_never_picked(self):
        self.assertIsNone(self.pick(lib.DELETE_MENU_ID, "Ответить", "Удалить у меня", "Delete for me", "Удалить"))

    def test_confirm_found_by_id(self):
        n = lib.node_by_id(dump("Отмена", "Удалить у меня", CONFIRM), lib.DELETE_CONFIRM_ID)
        self.assertEqual(n["desc"], "Удалить")
        self.assertIsNone(lib.node_by_id(dump("Отмена", CONFIRM), lib.DELETE_MENU_ID))

    def test_regression_bubble_with_delete_word_is_not_picked(self):
        bubble = "delete-me 120000\nЗашифровано\nОтправлено 17 нояб., 15:21"
        ns = dump(bubble, "Ответить", MENU)
        self.assertEqual(lib.node_by_id(ns, lib.DELETE_MENU_ID)["desc"], "Удалить")
        self.assertIsNone(lib.node_by_id(dump(bubble), lib.DELETE_MENU_ID))

    def test_real_dump_has_no_menu_and_bubble_not_returned(self):
        path = ("/var/lib/barechat-autobuild/run-ded717ea4682/scn/run-release-20261208T223239Z-1366932/"
                "38-delete-first-poll.xml")
        if not os.path.exists(path):
            self.skipTest("real dump absent")
        ns = lib.parse_dump(open(path, encoding="utf-8").read())
        self.assertIsNone(lib.node_by_id(ns, lib.DELETE_MENU_ID))
        self.assertIsNone(lib.node_by_id(ns, lib.DELETE_CONFIRM_ID))


# Live run 25/28: the delete action sits below the fold of the message menu, so a lookup in one
# static dump misses it. The step must swipe until the right button shows up, for the action and
# for the confirm, and still never pick the "Delete for me" button.
class FakeDev:
    """Frames by stage; a swipe moves to the next frame of the stage, a tap on a button of the
    stage's target moves to the next stage."""

    def __init__(self, stages):
        self.stages, self.stage, self.frame = stages, 0, 0
        self.taps, self.swipes = [], 0
        self.last_xml, self.saved, self.seq, self.made = "", [], 0, []

    def nodes(self):
        frames = self.stages[self.stage]
        descs = frames[min(self.frame, len(frames) - 1)]
        self.last_xml = "<xml>" + "|".join(d[0] if isinstance(d, tuple) else d for d in descs) + "</xml>"
        return dump(*descs)

    def save_xml(self, label, xml):
        self.seq += 1
        name = "%02d-%s.xml" % (self.seq, label)
        self.saved.append((name, xml))
        self.made.append(name)
        return name

    def adb(self, *a):
        if a[:3] == ("shell", "input", "swipe"):
            self.swipes += 1
            self.frame += 1
        return b""

    def tap_node(self, node):
        self.taps.append(node["desc"])
        self.stage, self.frame = min(self.stage + 1, len(self.stages) - 1), 0

    def wait_for(self, pred, secs=15, step=1.5):
        return self.nodes()

    def evidence(self, label):
        return label, self.nodes()


class SwipeToDelete(unittest.TestCase):
    def run_step(self, stages, peer=None):
        import scenario as sc
        dev = FakeDev(stages)
        r = sc.Runner.__new__(sc.Runner)
        r.dev, r.stamp, r.latency = dev, "120000", []
        r.compose = lambda text, replace_existing=False: None
        r.hide_keyboard = lambda: None
        r.settle = lambda: 0.0
        r.open_menu_for = lambda text: dev.nodes()
        r.peer = peer or (lambda *a: (False, ""))
        saved = (sc.time.sleep, os.environ.get("SCENARIO_PHONE"), sc.time.monotonic, sc.time.time)
        # Fake clock: a sleep advances it, so polling loops reach their deadline at once
        # instead of spinning for the real timeout.
        skew = [0.0]
        sc.time.sleep = lambda s: skew.__setitem__(0, skew[0] + s)
        sc.time.monotonic = lambda: saved[2]() + skew[0]
        sc.time.time = lambda: saved[3]() + skew[0]
        os.environ["SCENARIO_PHONE"] = "x"
        try:
            res = r.s_delete_message()
        finally:
            sc.time.sleep, sc.time.monotonic, sc.time.time = saved[0], saved[2], saved[3]
            if saved[1] is None:
                os.environ.pop("SCENARIO_PHONE", None)
            else:
                os.environ["SCENARIO_PHONE"] = saved[1]
        return dev, res

    def test_action_below_fold_found_after_swipe_and_for_me_not_picked(self):
        dev, res = self.run_step([
            [["Ответить", "Копировать"], ["Ответить", "Удалить у меня", MENU]],
            [["Отмена"], [CONFIRM]],
            [[GONE_RU]],
        ])
        self.assertEqual(dev.taps, ["Удалить", "Удалить"])
        self.assertGreaterEqual(dev.swipes, 1)
        self.assertNotIn("Удалить у меня", dev.taps)

    def test_confirm_below_fold_found_after_swipe(self):
        dev, res = self.run_step([
            [[MENU]],
            [["Отмена", "Подробнее"], ["Отмена", "Удалить у меня", CONFIRM]],
            [[GONE_RU]],
        ])
        self.assertEqual(dev.taps, ["Удалить", "Удалить"])
        self.assertNotIn("Удалить у меня", dev.taps)

    def test_step_regression_bubble_not_tapped_menu_by_id(self):
        bubble = "delete-me 120000\nЗашифровано"
        dev, res = self.run_step([
            [[bubble, "Ответить", MENU]],
            [[bubble, CONFIRM]],
            [[GONE_RU]],
        ])
        self.assertEqual(dev.taps, ["Удалить", "Удалить"])
        self.assertFalse(any(t.startswith("delete-me") for t in dev.taps))

    def test_step_only_bubble_no_tap_fails_no_delete_action(self):
        bubble = "delete-me 120000\nЗашифровано"
        dev, res = self.run_step([[[bubble]]])
        self.assertEqual(dev.taps, [])
        self.assertFalse(res[0])
        self.assertIn("no delete action in the message menu", res[2])

    def test_failed_delete_saves_menu_and_first_poll_dumps(self):
        dev, res = self.run_step([
            [["MENU-FRAME", MENU]],
            [[CONFIRM]],
            [["POLL-ONE"], ["POLL-TWO"]],
        ])
        self.assertFalse(res[0])
        files = dict(dev.saved)
        self.assertEqual(len(files), 2)
        menu = [n for n in files if n.endswith("-delete-menu.xml")][0]
        poll = [n for n in files if n.endswith("-delete-first-poll.xml")][0]
        self.assertIn("MENU-FRAME", files[menu])
        self.assertNotIn("POLL", files[menu])
        self.assertIn("POLL-ONE", files[poll])
        self.assertNotIn("POLL-TWO", files[poll])
        self.assertIn(menu, res[2])
        self.assertIn(poll, res[2])

    def test_passing_delete_saves_no_extra_dumps(self):
        dev, res = self.run_step([
            [["MENU-FRAME", MENU]],
            [[CONFIRM]],
            [[GONE_RU]],
        ], peer=lambda *a, c=iter(range(1, 99)): (True, "peer redacted ok room=enc redacted_from_sender=%d" % next(c)))
        self.assertTrue(res[0], res)
        self.assertEqual(dev.saved, [])

    def test_menu_item_default_pick_unchanged(self):
        import scenario as sc
        dev = FakeDev([[["Ответить"], ["Ответить", "Копировать"]]])
        r = sc.Runner.__new__(sc.Runner)
        r.dev = dev
        sc.time.sleep, old = (lambda s: None), sc.time.sleep
        try:
            n = r.menu_item(["Копировать"])
        finally:
            sc.time.sleep = old
        self.assertEqual(n["desc"], "Копировать")


class MenuWait(unittest.TestCase):
    """A failed uiautomator dump at the moment of the long press must not read as a missing bubble."""

    class Dev(FakeDev):
        def __init__(self, bad_first, always_bad=False):
            FakeDev.__init__(self, [[[TEXT]]])
            self.calls, self.bad_first, self.always_bad = 0, bad_first, always_bad
            self.pressed = []
            self.dump_failures = []

        def nodes(self):
            self.calls += 1
            if self.always_bad or self.calls <= self.bad_first:
                self.dump_failures = ["rc=0 ERROR: could not get idle state. "]
                return []
            self.dump_failures = []
            return FakeDev.nodes(self)

        def long_press(self, node):
            self.pressed.append(node["desc"])

    def runner(self, dev):
        import scenario as sc
        r = sc.Runner.__new__(sc.Runner)
        r.dev, r.stamp, r.latency = dev, "120000", []
        r.hide_keyboard = lambda: None
        r.settle = lambda: 0.0
        r.compose = lambda text, replace_existing=False: None
        r.peer = lambda *a: (False, "")
        dev.wait_for = lambda pred, secs=15, step=1.5, d=dev: sc.Device.wait_for(d, pred, secs, step)
        return sc, r

    def patched(self, sc):
        clock = [0.0]

        def sleep(s):
            clock[0] += s

        class T:
            pass
        t = T()
        t.sleep, t.time = sleep, lambda: clock[0]
        return unittest.mock.patch.object(sc, "time", t)

    def test_bubble_found_after_failed_dump(self):
        dev = self.Dev(bad_first=1)
        sc, r = self.runner(dev)
        with self.patched(sc):
            ns = r.open_menu_for(TEXT)
        self.assertIsNotNone(ns)
        self.assertEqual(len(dev.pressed), 1)
        self.assertTrue(dev.pressed[0].startswith(TEXT))

    def test_delete_setup_failure_names_dump_error(self):
        dev = self.Dev(bad_first=0, always_bad=True)
        sc, r = self.runner(dev)
        old = os.environ.get("SCENARIO_PHONE")
        os.environ["SCENARIO_PHONE"] = "x"
        try:
            with self.patched(sc):
                res = r._delete_measure(TEXT)
        finally:
            if old is None:
                os.environ.pop("SCENARIO_PHONE", None)
            else:
                os.environ["SCENARIO_PHONE"] = old
        self.assertIsInstance(res, dict)
        self.assertIn("uiautomator dump failed", res["failed"])
        self.assertIn("could not get idle state", res["failed"])


class ComposerWait(unittest.TestCase):
    """Run 7e11a785: one failed dump right before typing crashed the delete step with an
    IndexError. The composer lookup must wait for a fresh dump and name a lasting dump error."""

    class Dev(MenuWait.Dev):
        def __init__(self, bad_first, always_bad=False):
            MenuWait.Dev.__init__(self, bad_first, always_bad)
            self.stages = [[["EDIT"]]]

        def nodes(self):
            ns = MenuWait.Dev.nodes(self)
            return lib.parse_dump('<hierarchy><node class="android.widget.EditText" text="" '
                                  'content-desc="" bounds="[0,900][400,990]"/></hierarchy>') if ns else ns

    def test_field_found_after_failed_dump(self):
        dev = self.Dev(bad_first=2)
        sc, r = MenuWait.runner(self, dev)
        with MenuWait.patched(self, sc):
            field = r.composer(dev.nodes())
        self.assertEqual(field["cls"], "EditText")
        self.assertEqual(dev.calls, 3)

    def test_lasting_dump_failure_names_error_not_index(self):
        dev = self.Dev(bad_first=0, always_bad=True)
        sc, r = MenuWait.runner(self, dev)
        with MenuWait.patched(self, sc):
            with self.assertRaises(RuntimeError) as cm:
                r.composer(dev.nodes())
        self.assertIn("uiautomator dump failed", str(cm.exception))
        self.assertIn("could not get idle state", str(cm.exception))


class BlindDeleteStep(unittest.TestCase):
    """The delete step on a loaded host: polls that could not be read (uiautomator dump failed)
    are no answer from the app. Scripted polls (cost_s, kind) with a fake clock."""

    ERR = "rc=0 ERROR: could not get idle state."

    class Dev(FakeDev):
        def __init__(self, scripts, clock):
            FakeDev.__init__(self, [[[MENU]], [[CONFIRM]], [[GONE_RU]]])
            self.scripts, self.clock, self.cur, self.dump_failures = list(scripts), clock, [], []
            self.composed = []

        def tap_node(self, node):
            FakeDev.tap_node(self, node)
            if self.stage == 2:
                self.cur = list(self.scripts.pop(0))

        def nodes(self):
            if self.stage < 2:
                return FakeDev.nodes(self)
            cost, kind = self.cur.pop(0) if len(self.cur) > 1 else self.cur[0]
            self.clock[0] += cost
            if kind == "blind":
                self.dump_failures = [BlindDeleteStep.ERR]
                self.last_xml = ""
                return []
            self.dump_failures = []
            self.last_xml = "<xml>%s</xml>" % kind
            return dump(GONE_RU if kind == "label" else PEER)

    def run_step(self, scripts):
        import scenario as sc
        clock = [0.0]
        dev = self.Dev(scripts, clock)
        r = sc.Runner.__new__(sc.Runner)
        r.dev, r.stamp, r.latency = dev, "120000", []
        r.compose = lambda text, replace_existing=False: (dev.composed.append(text), setattr(dev, "stage", 0),
                                                          setattr(dev, "frame", 0))
        r.hide_keyboard = lambda: None
        r.settle = lambda: 0.0
        r.open_menu_for = lambda text: FakeDev.nodes(dev)
        counter = iter(range(1, 999))
        r.peer = lambda *a: (True, "peer redacted ok room=enc redacted_from_sender=%d" % next(counter))

        class T:
            monotonic = staticmethod(lambda: clock[0])
            time = staticmethod(lambda: clock[0])

            @staticmethod
            def sleep(s):
                clock[0] += s
        old = os.environ.get("SCENARIO_PHONE")
        os.environ["SCENARIO_PHONE"] = "x"
        try:
            with unittest.mock.patch.object(sc, "time", T):
                res = r.s_delete_message()
        finally:
            if old is None:
                os.environ.pop("SCENARIO_PHONE", None)
            else:
                os.environ["SCENARIO_PHONE"] = old
        return dev, res

    BLIND_RUN = [(0.5, "none")] + [(5.0, "blind")] * 12 + [(0.5, "label")]

    def test_blind_run_then_label_retries_once_with_fresh_message(self):
        dev, res = self.run_step([self.BLIND_RUN, [(0.8, "label")]])
        self.assertEqual(len(dev.composed), 2)
        self.assertNotEqual(dev.composed[0], dev.composed[1])
        self.assertTrue(res[0], res)

    def test_two_inconclusive_samples_fail_naming_blind_polls_not_late(self):
        dev, res = self.run_step([self.BLIND_RUN, self.BLIND_RUN])
        self.assertEqual(len(dev.composed), 2)
        self.assertFalse(res[0])
        self.assertIn("blind poll(s)", res[2])
        self.assertIn("host load", res[2])
        self.assertIn("could not get idle state", res[2])
        self.assertNotIn("shown late", res[2])

    def test_read_poll_without_label_after_limit_is_late_fail_no_retry(self):
        dev, res = self.run_step([[(0.5, "none"), (11.0, "none"), (3.0, "label")]])
        self.assertEqual(len(dev.composed), 1)
        self.assertFalse(res[0])
        self.assertIn("shown late after", res[2])

    def test_label_at_first_read_poll_is_ok(self):
        dev, res = self.run_step([[(0.8, "label")]])
        self.assertTrue(res[0], res)
        self.assertEqual(len(dev.composed), 1)
        self.assertIn("after 800 ms", res[2])

    def test_all_blind_says_screen_unreadable_with_last_error(self):
        dev, res = self.run_step([[(5.0, "blind")], [(5.0, "blind")]])
        self.assertFalse(res[0])
        self.assertIn("screen unreadable", res[2])
        self.assertIn("could not get idle state", res[2])
        self.assertNotIn("loss: not seen", res[2])
