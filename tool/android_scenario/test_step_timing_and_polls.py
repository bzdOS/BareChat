# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_STEP_TIMING_AND_POLLS
# purpose: (a) a step's row in steps.tsv and its OK/FAIL line carry `ms` equal to the elapsed time of
#   a faked clock, last column, older columns unchanged; (b) every fixed sleep that was replaced by
#   a poll returns early when the condition holds at once (fake clock: elapsed below the old
#   sleep) and still fails with its reason after the same bound when it never holds.
# input: none. output: pytest result. sideEffects: none (fake clock, fake device, no sleeping).
# END_TEST_STEP_TIMING_AND_POLLS

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import media_fixtures as mf  # noqa: E402
import scenario as scn  # noqa: E402
import scenario_lib as lib  # noqa: E402


class Clock:
    def __init__(self):
        self.t = 100.0

    def now(self):
        return self.t

    def sleep(self, s):
        self.t += s


def node(cls="Button", text="", desc="", rid="", b=(0, 100, 400, 200), checked=False):
    return {"cls": cls, "text": text, "desc": desc, "rid": rid, "pkg": "", "bounds": b, "checked": checked}


class FakeDev:
    """nodes() costs `dump_s` of fake time and returns `screens(elapsed)`."""

    def __init__(self, clock, screens, dump_s=0.0):
        self.clock, self.screens, self.dump_s, self.reads = clock, screens, dump_s, 0
        self.t0 = clock.t
        self.taps = []
        self.dump_failures = []

    def nodes(self):
        self.reads += 1
        self.clock.t += self.dump_s
        return self.screens(self.clock.t - self.t0)

    def tap_node(self, n):
        self.taps.append(n)

    def adb(self, *a, **k):
        return ""


def runner(clock, dev, monkeypatch):
    r = scn.Runner(dev, {})
    r.clock = clock.now
    monkeypatch.setattr(scn.time, "sleep", clock.sleep)
    monkeypatch.setattr(scn.time, "time", clock.now)
    monkeypatch.setattr(scn.time, "monotonic", clock.now)
    monkeypatch.setattr(mf.time, "sleep", clock.sleep)
    return r


# ---- (a) ms column ------------------------------------------------------------------------------

def test_row_and_line_carry_elapsed_ms_of_the_fake_clock(monkeypatch, capsys):
    clock = Clock()
    dev = FakeDev(clock, lambda e: [])
    dev.evidence = lambda n: ("00-" + n, [])
    r = runner(clock, dev, monkeypatch)
    ok = r.step("slow-step", lambda: (clock.sleep(12.345) or True, "", ""))
    bad = r.step("bad-step", lambda: (clock.sleep(2) or False, "", "boom"))
    out = capsys.readouterr().out.splitlines()
    assert ok and not bad
    assert r.row_ms == [12345, 2000]
    assert out[0] == "OK slow-step ms=12345"
    assert out[-1].startswith("FAIL bad-step boom") and out[-1].endswith(" ms=2000")
    table = lib.steps_table(r.rows, "release", "sha", r.row_ms).splitlines()
    assert table[1] == "step\tresult\tmethod\tevidence\treason\tms"
    cols = [t.split("\t") for t in table[2:]]
    assert [c[0] for c in cols] == ["slow-step", "bad-step"]
    assert [c[1] for c in cols] == ["OK", "FAIL"]
    assert [c[-1] for c in cols] == ["12345", "2000"] and all(len(c) == 6 for c in cols)
    assert cols[1][4] == "boom"  # reason column unchanged, ms appended after it


def test_table_without_ms_is_the_old_five_column_table():
    t = lib.steps_table([("a", True, [], "")], "release", "sha").splitlines()
    assert t[1] == "step\tresult\tmethod\tevidence\treason" and len(t[2].split("\t")) == 5


def test_skip_row_has_zero_ms_not_a_borrowed_one(monkeypatch):
    clock = Clock()
    dev = FakeDev(clock, lambda e: [])
    dev.evidence = lambda n: ("00-" + n, [])
    r = runner(clock, dev, monkeypatch)
    clock.sleep(50)  # time passes outside any step
    r.skip("later", "because")
    assert r.row_ms == [0]


# ---- (b) polls ----------------------------------------------------------------------------------

def test_poll_until_early_and_bounded():
    c = Clock()
    ns, held = lib.poll_until(lambda: "x", lambda n: True, c.now, c.sleep, 5)
    assert held and c.t == 100.0
    c = Clock()
    reads = []
    ns, held = lib.poll_until(lambda: reads.append(1) or "y", lambda n: False, c.now, c.sleep, 5, 0.4)
    assert not held and ns == "y" and abs(c.t - 105.0) < 1e-9 and len(reads) > 5


SEND = node(text="Send")
EMPTY_COMPOSER = node(cls="EditText", text="")
TEXT_COMPOSER = node(cls="EditText", text="hello")


def test_send_composer_returns_early_when_everything_holds(monkeypatch):
    c = Clock()
    dev = FakeDev(c, lambda e: [SEND, EMPTY_COMPOSER])
    r = runner(c, dev, monkeypatch)
    r.send_composer()
    assert c.t - 100.0 < 1.5 + 2 and c.t == 100.0 and dev.taps == [SEND]


def test_send_composer_still_falls_back_to_enter_after_the_same_bounds(monkeypatch):
    c = Clock()
    dev = FakeDev(c, lambda e: [SEND, TEXT_COMPOSER])  # the text never leaves the composer
    keys = []
    dev.adb = lambda *a, **k: keys.append(a) or ""
    r = runner(c, dev, monkeypatch)
    r.send_composer()
    assert any("KEYCODE_ENTER" in a for a in keys)
    assert any("left the text" in n for n in r.notes)
    # old: 1.5 s + 2 s fixed, then the enter key's own 2 s; the polls end at the same bounds
    assert abs(c.t - (100.0 + 2 + 2)) < 1e-6  # button was there at once, only the 2 s composer bound + enter 2 s


def test_send_composer_without_send_button_waits_the_old_1_5_s(monkeypatch):
    c = Clock()
    dev = FakeDev(c, lambda e: [EMPTY_COMPOSER])
    keys = []
    dev.adb = lambda *a, **k: keys.append(a) or ""
    r = runner(c, dev, monkeypatch)
    r.send_composer()
    assert any("KEYCODE_ENTER" in a for a in keys)
    assert abs(c.t - (100.0 + 1.5 + 2)) < 1e-6


ROOM = "RoomX"
ROW = node(desc=ROOM)


def test_open_room_returns_early_and_keeps_its_bound(monkeypatch):
    c = Clock()
    opened = [node(desc="Back", rid="chat.back"), node(text=ROOM), EMPTY_COMPOSER]
    monkeypatch.setattr(lib, "is_room_open", lambda ns: any(n["cls"] == "EditText" for n in ns))
    monkeypatch.setattr(lib, "ensure_chat_list", lambda *a, **k: "")
    monkeypatch.setattr(lib, "is_chat_list", lambda ns: ns and ns[0] is ROW)
    seen = {"tapped": False}
    dev = FakeDev(c, lambda e: opened if seen["tapped"] else [ROW])
    dev.tap_node = lambda n: seen.update(tapped=True)
    r = runner(c, dev, monkeypatch)
    ns = r.open_room(ROOM)
    assert ns == opened and c.t == 100.0  # old: 3 s fixed
    # never opens: the poll ends at the old 3 s bound and hands back the last read
    c2 = Clock()
    dev2 = FakeDev(c2, lambda e: [ROW] if not seen2["t"] else [node(text="splash")])
    seen2 = {"t": False}
    dev2.tap_node = lambda n: seen2.update(t=True)
    r2 = runner(c2, dev2, monkeypatch)
    ns = r2.open_room(ROOM)
    assert ns == [node(text="splash")] and abs(c2.t - 103.0) < 1e-6


def test_autosave_switch_polls_return_early_and_miss_after_the_bound(monkeypatch):
    needle = lib.arb_strings(["roomSettingsAutoSaveMedia"])
    sw = node(text=needle[0], checked=True)
    c = Clock()
    dev = FakeDev(c, lambda e: [sw])
    ns, held = mf._settle(dev, lambda x: lib.find(x, needle) is not None, 2)
    assert held and c.t == 100.0  # old: 2 s fixed
    c = Clock()
    monkeypatch.setattr(mf.time, "sleep", c.sleep)
    monkeypatch.setattr(mf.time, "monotonic", c.now)
    dev = FakeDev(c, lambda e: [])
    ns, held = mf._settle(dev, lambda x: lib.find(x, needle) is not None, 2)
    assert not held and abs(c.t - 102.0) < 1e-6


def test_wait_for_default_pause_is_short_and_bound_is_kept(monkeypatch):
    c = Clock()
    dev = scn.Device("serial", "/nonexistent")
    dev.nodes = lambda: []
    monkeypatch.setattr(scn.time, "time", c.now)
    monkeypatch.setattr(scn.time, "sleep", c.sleep)
    assert dev.wait_for(lambda n: False, 15) == []
    assert 15 <= c.t - 100.0 < 15.5  # same 15 s bound, polled every 0.5 s (was 1.5 s)
    c = Clock()
    monkeypatch.setattr(scn.time, "time", c.now)
    monkeypatch.setattr(scn.time, "sleep", c.sleep)
    assert dev.wait_for(lambda n: True, 15) == [] and c.t == 100.0


def test_autosave_and_saved_file_pauses_are_sub_second_with_unchanged_bounds():
    assert mf.AUTOSAVE_POLL_S <= 0.5 and mf.SAVE_FILE_POLL_S <= 0.5
    assert mf.AUTOSAVE_WAIT_S >= 3 and mf.SAVE_FILE_WAIT_S >= 2


# ---- peer.py fetchmedia name poll (was a fixed 5 s pause between timeline reads) ----------------

def _fetchmedia(tmp, script_body, wait_s, clock):
    import tempfile  # noqa: F401
    import test_peer_fetchmedia as tpf
    from unittest import mock
    run = tpf.Run(tmp)
    if script_body:
        run.script(script_body)
    pauses = []
    clock.sleep_log = pauses

    def sleep(s):
        pauses.append(s)
        clock.sleep(s)
    import types
    # a stand-in module only for peer.py: patching the global time module would also catch
    # subprocess's own internal sleeps and make the fake clock run ahead
    fake_time = types.SimpleNamespace(sleep=sleep, time=clock.now)
    with mock.patch.object(tpf.peer, "time", fake_time):
        rc = run.main(["fetchmedia", "enc", "name:x.bin", tmp, str(wait_s)])
    return rc, pauses, run


def test_fetchmedia_returns_at_once_when_the_event_is_there(tmp_path):
    c = Clock()
    rc, pauses, _ = _fetchmedia(str(tmp_path), None, 60, c)
    assert rc == 0 and pauses == [] and c.t == 100.0  # old: the same, but a miss cost 5 s per round


def test_fetchmedia_polls_sub_second_and_fails_not_found_after_the_same_bound(tmp_path):
    c = Clock()
    rc, pauses, run = _fetchmedia(str(tmp_path), 'echo \'{"ok":true,"events":[]}\'\n', 3, c)
    assert rc == 1 and pauses and max(pauses) <= 0.5  # old pause: 5 s
    assert 3 <= c.t - 100.0 < 3.6  # bound WAIT_S=3 kept
    assert [k for k, _ in run.timeouts].count("fetch-media") == 0  # never fetched: not_found
