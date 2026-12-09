# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_MEDIA_STEPS
# purpose: Offline tests of the media steps with a fake device and a fake peer: OK and FAIL paths
#   (old binary, bubble never shown, sha mismatch, file missing from album, file gone after redact),
#   the SCENARIO_MEDIA switch in Scenario.plan() and the peer.py sendfile/fetchmedia/redactev verbs.
# END_TEST_MEDIA_STEPS

import hashlib
import json
import os
import shutil
import sys
import tempfile
import unittest
import unittest.mock
from xml.sax.saxutils import quoteattr

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import media_fixtures as mf  # noqa: E402
import scenario_lib as lib  # noqa: E402


def dump(*descs, rid=""):
    rows = ['<node class="android.widget.Button" text="" content-desc=%s resource-id="%s" bounds="[0,%d][400,%d]"/>'
            % (quoteattr(d), rid, 100 + i * 100, 190 + i * 100) for i, d in enumerate(descs)]
    return lib.parse_dump("<hierarchy>" + "".join(rows) + "</hierarchy>")


class FakeDev:
    def __init__(self, outdir, screens=None, album=None):
        self.outdir, self.screens, self.album = outdir, screens or [[]], album or {}
        self.dump_failures, self.calls, self.i = [], [], 0
        self.query_out = "Row: 0 _id=42\n"

    def nodes(self):
        n = self.screens[min(self.i, len(self.screens) - 1)]
        self.i += 1
        return n

    def wait_for(self, pred, secs=15, step=1.5):
        ns = []
        for _ in range(3):
            ns = self.nodes()
            if pred(ns):
                return ns
        return ns

    def evidence(self, label):
        return label + ".xml", self.nodes()

    def tap_node(self, node):
        self.calls.append(("tap", node["desc"]))

    def adb(self, *a):
        self.calls.append(a)
        if len(a) == 2 and a[0] == "shell" and a[1].startswith("content query"):
            return self.query_out
        if a[:2] == ("shell", "ls"):
            return "\n".join(self.album.get(a[2], []))
        if a[:2] == ("shell", "sha256sum"):
            return "%s  %s" % (self.album.get(a[2], "") if not isinstance(self.album.get(a[2]), list) else "", a[2])
        return ""


class FakeRunner:
    def __init__(self, dev, peer=None):
        self.dev, self.stamp = dev, "1"
        self.rooms = {"names": {"enc": "RoomX"}}
        self.peer_env = {"BC_CONSOLE_BIN": "/x/bc_console"}
        self.peer = peer or (lambda *a: (True, json.dumps({"ok": True, "event_id": "$e", "sha256": "0" * 64})))
        self.peer_calls = []
        self.opened = []

    def open_room(self, name):
        self.opened.append(name)
        return self.dev.nodes()

    def s_open_enc(self, key="enc"):
        self.opened.append(self.rooms["names"][key])
        return True, "open-enc-chat.xml", ""

    def room_guard(self, ns, key="enc"):
        import scenario as sc
        return sc.Runner.room_guard(self, ns, key)

    def peer_full(self, *a, **kw):
        self.peer_calls.append(a)
        self.peer_kwargs = kw
        return self.peer(*a)


REAL_CHECK = mf.console_has_send_file
NEW = unittest.mock.patch.object(mf, "console_has_send_file", lambda b, run=None: True)


class Recv(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        NEW.start()
        self.addCleanup(NEW.stop)
        self.addCleanup(self.tmp.cleanup)

    def run_recv(self, kind, screens, peer=None):
        r = FakeRunner(FakeDev(self.tmp.name, screens), peer)
        return mf.step_recv(r, kind), r

    def test_ok_file_name_shown(self):
        (ok, _, note), r = self.run_recv("nonlatin", [dump("отчёт-тест.pdf\nOpen file")])
        self.assertTrue(ok, note)
        self.assertEqual(r.peer_calls[0][:2], ("sendfile", "enc"))
        self.assertEqual(r.peer_calls[0][3], "file")

    def test_fail_bubble_never_appears(self):
        (ok, _, note), _ = self.run_recv("archive", [dump("hello")])
        self.assertFalse(ok)
        self.assertIn("media-test.zip", note)

    def test_images_multi_needs_both_names(self):
        (ok, _, note), r = self.run_recv("images_multi", [dump("media-multi-1.jpg")])
        self.assertFalse(ok)
        self.assertIn("media-multi-2.jpg", note)
        self.assertEqual(len(r.peer_calls), 2)
        (ok, _, note), _ = self.run_recv("images_multi", [dump("media-multi-1.jpg", "media-multi-2.jpg")])
        self.assertTrue(ok, note)

    def test_image_without_name_accepted_by_marker_growth(self):
        (ok, _, _), _ = self.run_recv("image", [dump("x"), dump("View full image")])
        self.assertTrue(ok)

    def test_fail_peer_send_fails(self):
        (ok, _, note), _ = self.run_recv("video", [dump("a")], peer=lambda *a: (False, '{"ok": false, "error": "queued"}'))
        self.assertFalse(ok)
        self.assertIn("peer sendfile failed", note)

    def test_old_binary_fails(self):
        NEW.stop()
        try:
            with unittest.mock.patch.object(mf, "console_has_send_file", lambda b, run=None: False):
                r = FakeRunner(FakeDev(self.tmp.name))
                ok, _, note = mf.step_recv(r, "file")
        finally:
            NEW.start()
        self.assertFalse(ok)
        self.assertEqual(note, "peer console has no send-file (old binary)")

    def test_usage_check_reads_stderr(self):
        res = lambda err: (lambda *a, **k: unittest.mock.Mock(stderr=err, stdout=""))
        self.assertTrue(REAL_CHECK("b", run=res("usage: bc-console <send|send-file|x>")))
        self.assertFalse(REAL_CHECK("b", run=res("usage: bc-console <send|x>")))


class Send(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        sl = unittest.mock.patch.object(mf.time, "sleep", lambda s_: None)
        sl.start()
        self.addCleanup(sl.stop)
        NEW.start()
        self.addCleanup(NEW.stop)
        self.addCleanup(self.tmp.cleanup)

    def run_send(self, kind, sha_of_fetch, screens=None):
        def peer(*a):
            if a[0] == "fetchmedia":
                return True, json.dumps({"ok": True, "sha256": sha_of_fetch(), "path": "/nonexistent"})
            return True, "{}"
        dev = FakeDev(self.tmp.name, screens or [dump("Share to...", "RoomX", "send-1-media-test.pdf")])
        r = FakeRunner(dev, peer)
        return mf.step_send(r, "file"), dev

    def test_ok_when_sha_equal(self):
        want = []
        orig = mf.make_fixture

        def spy(*a, **k):
            fx = orig(*a, **k)
            want.append(fx["sha256"])
            return fx
        with unittest.mock.patch.object(mf, "make_fixture", spy):
            def peer_sha():
                return want[0]
            (ok, _, note), dev = self.run_send("file", peer_sha)
        self.assertTrue(ok, note)
        self.assertTrue(any(c[0] == "push" for c in dev.calls))
        self.assertTrue(any(c[:4] == ("shell", "am", "start", "-a") and "android.intent.action.SEND" in c for c in dev.calls))

    def test_fail_sha_mismatch(self):
        (ok, _, note), _ = self.run_send("file", lambda: "f" * 64)
        self.assertFalse(ok)
        self.assertIn("sha256 mismatch", note)

    def test_fail_room_not_in_share_target(self):
        (ok, _, note), _ = self.run_send("file", lambda: "", screens=[dump("Share to...", "Other")])
        self.assertFalse(ok)
        self.assertIn("share target", note)


class ShareContentUri(unittest.TestCase):
    FX = {"name": "send-1-media-test.pdf", "path": "/x/a.pdf", "mime": "application/pdf"}

    def setUp(self):
        NEW.start()
        self.addCleanup(NEW.stop)
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        sl = unittest.mock.patch.object(mf.time, "sleep", lambda s_: None)
        sl.start()
        self.addCleanup(sl.stop)

    def share(self, fx=None, query_out="Row: 0 _id=42\n"):
        dev = FakeDev(self.tmp.name)
        dev.query_out = query_out
        mf.share_to_app(dev, fx or self.FX)
        return dev

    def test_content_uri_with_grant_and_no_file_uri(self):
        dev = self.share()
        am = [c for c in dev.calls if c[:3] == ("shell", "am", "start")]
        self.assertEqual(len(am), 1)
        self.assertIn("content://media/external/file/42", am[0])
        self.assertIn("--grant-read-uri-permission", am[0])
        # the grant covers the intent data only: the same uri must be the data (-d) and the stream
        args = list(am[0])
        self.assertEqual(args[args.index("-d") + 1], "content://media/external/file/42")
        self.assertEqual(args[args.index("android.intent.extra.STREAM") + 1], "content://media/external/file/42")
        self.assertFalse([c for c in dev.calls if any("file://" in str(x) for x in c)])
        order = [c[0] if c[0] == "push" else " ".join(map(str, c))[:40] for c in dev.calls]
        scan = [i for i, c in enumerate(dev.calls) if "scan_volume" in c]
        self.assertEqual(len(scan), 1)
        self.assertLess(dev.calls.index([c for c in dev.calls if c[0] == "push"][0]), scan[0])
        self.assertLess(scan[0], dev.calls.index(am[0]), order)

    def test_nonlatin_spaced_name_quoted_for_remote_shell(self):
        import shlex as sx
        name = "send-1-отчёт тест.pdf"
        dev = self.share(dict(self.FX, name=name))
        q = [c for c in dev.calls if len(c) == 2 and c[1].startswith("content query")]
        self.assertEqual(len(q), 1)
        argv = sx.split(q[0][1])  # what the device's sh sees
        where = argv[argv.index("--where") + 1]
        self.assertEqual(where, "_display_name='%s' AND relative_path='Download/'" % name)
        self.assertIn(name, q[0][1])

    def test_no_id_after_bounded_requery_names_file_and_sends_nothing(self):
        dev = FakeDev(self.tmp.name)
        dev.query_out = "No result found.\n"
        with self.assertRaises(mf.ShareError) as cm:
            mf.share_to_app(dev, self.FX)
        self.assertIn(self.FX["name"], str(cm.exception))
        self.assertIn("No result found", str(cm.exception))
        self.assertEqual(len([c for c in dev.calls if len(c) == 2 and c[1].startswith("content query")]),
                         mf.MEDIA_ID_TRIES)
        self.assertFalse([c for c in dev.calls if c[:3] == ("shell", "am", "start")])

    def test_id_found_on_later_requery(self):
        dev = FakeDev(self.tmp.name)
        outs = ["", "No result found.", "Row: 0 _id=7"]
        dev.query_out = None
        real = dev.adb

        def adb(*a):
            if len(a) == 2 and a[1].startswith("content query"):
                dev.calls.append(a)
                return outs.pop(0)
            return real(*a)
        dev.adb = adb
        mf.share_to_app(dev, self.FX)
        self.assertTrue([c for c in dev.calls if "content://media/external/file/7" in c])

    def test_step_send_no_id_fails_with_reason_and_returns_to_list(self):
        dev = FakeDev(self.tmp.name, [dump("Share to...", "RoomX")])
        dev.query_out = ""
        r = FakeRunner(dev)
        with unittest.mock.patch.object(mf.lib, "ensure_chat_list", lambda d, sleep=None, **k: dev.calls.append(("ensure",)) or "") as _:
            ok, _, note = mf.step_send(r, "file")
        self.assertFalse(ok)
        self.assertIn("MediaStore has no id for", note)
        self.assertIn(("ensure",), dev.calls)

    def test_step_send_room_not_listed_returns_to_chat_list_before_failure(self):
        dev = FakeDev(self.tmp.name, [dump("Share to...", "Other")])
        r = FakeRunner(dev)
        seen = []
        with unittest.mock.patch.object(mf.lib, "ensure_chat_list", lambda d, sleep=None, **k: seen.append(1) or ""):
            ok, _, note = mf.step_send(r, "file")
        self.assertFalse(ok)
        self.assertIn("share target", note)
        self.assertEqual(seen, [1])

    def test_share_into_room_taps_list_item_not_chat_header(self):
        # first dump: the open chat (header carries the room name); then the share page.
        chat = dump("RoomX")
        page = dump("Share to...", "RoomX")
        dev = FakeDev(self.tmp.name, [chat, chat, page])
        r = FakeRunner(dev)
        taps_at = []
        orig = dev.tap_node
        dev.tap_node = lambda n: (taps_at.append(n["bounds"]), orig(n))
        with unittest.mock.patch.object(mf.lib, "ensure_chat_list", lambda d, sleep=None, **k: ""):
            why = mf._share_into_room(r, self.FX, "enc")
        self.assertEqual(why, "")
        self.assertEqual(taps_at, [page[1]["bounds"]])
        self.assertNotEqual(page[1]["bounds"], chat[0]["bounds"])

    def test_share_page_never_opens_taps_nothing(self):
        dev = FakeDev(self.tmp.name, [dump("RoomX", "Room settings")])
        r = FakeRunner(dev)
        seen = []
        with unittest.mock.patch.object(mf.lib, "ensure_chat_list", lambda d, sleep=None, **k: seen.append(1) or ""):
            why = mf._share_into_room(r, self.FX, "enc")
        self.assertIn("share page did not open", why)
        self.assertIn("RoomX", why)
        self.assertEqual([c for c in dev.calls if c[0] == "tap"], [])
        self.assertEqual(seen, [1])

    def test_share_into_room_failure_returns_to_chat_list(self):
        dev = FakeDev(self.tmp.name, [dump("Share to...", "Other")])
        r = FakeRunner(dev)
        seen = []
        with unittest.mock.patch.object(mf.lib, "ensure_chat_list", lambda d, sleep=None, **k: seen.append(1) or ""):
            why = mf._share_into_room(r, self.FX, "enc")
        self.assertIn("share target", why)
        self.assertEqual(seen, [1])

    def test_images_multi_opens_room_when_attach_missing(self):
        dev = PickerDev(self.tmp.name)
        dev.state = "list_off"  # no screen known: attach never shown
        r = FakeRunner(dev)
        why, _ = mf.pick_and_send_via_app(dev, ["a", "b"], lambda: r.open_room("RoomX"))
        self.assertEqual(r.opened, ["RoomX"])
        self.assertIn("attach sheet did not open", why)

    def test_images_multi_attach_present_does_not_open_room(self):
        (ok, _, note), dev, r = PickerRoute.run_multi(self.make_route())
        self.assertTrue(ok, note)
        self.assertEqual(r.opened, [])

    def make_route(self):
        t = PickerRoute()
        t.tmp = self.tmp
        return t


class SendKinds(unittest.TestCase):
    """Send direction for every kind: the fake peer answers fetchmedia by file name from the real
    fixtures the step built; `omit`/`bad` break one name."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        NEW.start()
        self.addCleanup(NEW.stop)
        self.addCleanup(self.tmp.cleanup)
        sl = unittest.mock.patch.object(mf.time, "sleep", lambda s: None)
        sl.start()
        self.addCleanup(sl.stop)

    def run_kind(self, kind, omit=(), bad=(), large_small=False):
        fx = {}
        orig = mf.make_fixture

        def spy(k, outdir, name=None, size=None):
            f = orig(k, outdir, name, size)
            fx[f["name"]] = f
            return f

        def peer(*a):
            if a[0] != "fetchmedia":
                return True, "{}"
            n = a[2][5:]
            if n in omit:
                return False, json.dumps({"ok": False, "error": "not_found"})
            f = fx[n]
            os.makedirs(os.path.join(self.tmp.name, "media-fetched"), exist_ok=True)
            shutil.copy(f["path"], os.path.join(self.tmp.name, "media-fetched", n))  # console saves OUTDIR/<name>
            return True, json.dumps({"ok": True, "event_id": "$e", "msgtype": "m.image", "name": n, "size": 1,
                                     "has_thumbnail": False, "video_note": False, "voice": False,
                                     "sha256": "e" * 64 if n in bad else f["sha256"]})
        dev = FakeDev(self.tmp.name, [dump("Share to...", "RoomX")])
        r = FakeRunner(dev, peer)
        with unittest.mock.patch.object(mf, "make_fixture", spy):
            if large_small:
                with unittest.mock.patch.object(mf, "LARGE_SIZE", 3000), \
                        unittest.mock.patch.object(mf, "write_large",
                                                   lambda p, size=3000, chunk=1000: orig_write(p, 3000, 1000)):
                    res = mf.step_send(r, kind)
            else:
                res = mf.step_send(r, kind)
        return res, dev, r

    def test_ok_each_new_send_kind(self):
        for kind in ("archive", "nonlatin", "image", "image_exif", "video"):
            (ok, _, note), dev, r = self.run_kind(kind)
            self.assertTrue(ok, "%s: %s" % (kind, note))
            self.assertEqual(len([c for c in r.peer_calls if c[0] == "fetchmedia"]), 1, kind)
            self.assertTrue(any("android.intent.action.SEND" in c for c in dev.calls), kind)

    def test_exif_lost_fails(self):
        # peer returns the plain image's path with the exif fixture's sha: EXIF check must object
        fx = {}
        orig = mf.make_fixture
        plain = orig("image", self.tmp.name, "plain.jpg")

        def spy(k, outdir, name=None, size=None):
            f = orig(k, outdir, name, size)
            fx[f["name"]] = f
            return f

        def peer(*a):
            if a[0] == "fetchmedia":
                f = fx[a[2][5:]]
                os.makedirs(os.path.join(self.tmp.name, "media-fetched"), exist_ok=True)
                shutil.copy(plain["path"], os.path.join(self.tmp.name, "media-fetched", f["name"]))
                return True, json.dumps({"ok": True, "name": f["name"], "sha256": f["sha256"]})
            return True, "{}"
        r = FakeRunner(FakeDev(self.tmp.name, [dump("Share to...", "RoomX")]), peer)
        with unittest.mock.patch.object(mf, "make_fixture", spy):
            ok, _, note = mf.step_send(r, "image_exif")
        self.assertFalse(ok)
        self.assertIn("EXIF Make lost", note)

    def test_fail_nothing_from_app_names_file(self):
        (ok, _, note), _, _ = self.run_kind("archive", omit=("send-1-media-test.zip",))
        self.assertFalse(ok)
        self.assertIn("no event named send-1-media-test.zip", note)

    def test_large_send_one_fetch_call_with_large_wait(self):
        fx = {}
        orig = mf.make_fixture

        def spy(k, outdir, name=None, size=None):
            f = orig(k, outdir, name, size)
            fx[f["name"]] = f
            return f

        def peer(*a):
            if a[0] != "fetchmedia":
                return True, "{}"
            f = fx[a[2][5:]]
            return True, json.dumps({"ok": True, "path": f["path"], "sha256": f["sha256"]})
        r = FakeRunner(FakeDev(self.tmp.name, [dump("Share to...", "RoomX")]), peer)
        with unittest.mock.patch.object(mf, "make_fixture", spy), \
                unittest.mock.patch.object(mf, "write_large", lambda p, size=0, chunk=0: orig_write(p, 3000, 1000)):
            ok, _, note = mf.step_send(r, "file_large")
        self.assertTrue(ok, note)
        fetches = [c for c in r.peer_calls if c[0] == "fetchmedia"]
        self.assertEqual(len(fetches), 1)
        self.assertEqual(fetches[0][4], str(mf.LARGE_WAIT_S))
        self.assertGreaterEqual(r.peer_kwargs["timeout"], 2 * mf.LARGE_WAIT_S)

    def test_small_send_uses_default_wait(self):
        (ok, _, note), _, r = self.run_kind("archive")
        self.assertTrue(ok, note)
        self.assertEqual([c[4] for c in r.peer_calls if c[0] == "fetchmedia"], [str(mf.FETCH_WAIT_S)])


orig_write = mf.write_large


DOC_PKG = "com.google.android.documentsui"


def screen(*rows):
    """rows: (text, rid, pkg). Each row is a visible node."""
    xml = "".join('<node class="android.widget.Button" text=%s content-desc="" resource-id=%s package="%s" '
                  'bounds="[0,%d][400,%d]"/>' % (quoteattr(t), quoteattr(rid), pkg, 100 + i * 100, 190 + i * 100)
                  for i, (t, rid, pkg) in enumerate(rows))
    return lib.parse_dump("<hierarchy>" + xml + "</hierarchy>")


class PickerDev(FakeDev):
    """Screen state machine: chat -> sheet -> recent -> documentsui(roots) -> list -> selected ->
    staged -> sent. A tap on a file in the list picks ONE file and closes the picker (as DocumentsUI
    does); a long-press starts multi-select. `broken` removes one thing to make a stage fail."""
    N1, N2 = "send-1-media-multi-1.jpg", "send-1-media-multi-2.jpg"

    def __init__(self, outdir, broken=None):
        super().__init__(outdir)
        self.state, self.broken, self.staged, self.log = "chat", broken, [], []

    def nodes(self):
        b, I = self.broken, lib.SEMANTICS_IDS["chat"]
        app = lambda *rows: screen(*[(t, rid, "im.barechat.app") for t, rid in rows])
        ui = lambda *rows: screen(*[(t, "", DOC_PKG) for t in rows])
        st = self.state
        if st == "chat":
            return app(("RoomX", ""), ("", "" if b == "attach" else I["chat-composer-attach-file"]))
        if st == "sheet":
            return app(("", "" if b == "sheet" else I["attach-sheet-files"]))
        if st == "recent":
            return app(("", "" if b == "browse" else I["recent-files-browse"]))
        if st == "roots":
            return ui("Recent", "Downloads")
        if st == "list":
            return ui(self.N1, *([] if b == "second" else [self.N2]))
        if st == "selected":
            return ui(self.N1, *([] if b == "second" else [self.N2]), *([] if b == "confirm" else ["Select"]))
        if st in ("staged", "sent"):
            names = [(n, "") for n in self.staged if not (b == "staged" and n == self.N2)]
            return app(*names, ("", "" if b == "send" else I["chat-send-button"]))
        return []

    def _hit(self, node):
        return node["text"] or node["rid"].split(".", 1)[-1]

    def tap_node(self, node):
        h, st = self._hit(node), self.state
        self.calls.append(("tap", h))
        if st == "chat" and h == "chat-composer-attach-file":
            self.state = "sheet"
        elif st == "sheet":
            self.state = "recent"
        elif st == "recent":
            self.state = "roots"
        elif st == "roots" and h == "Downloads":
            self.state = "list"
        elif st == "list" and h in (self.N1, self.N2):
            self.staged, self.state = [h], "staged"  # single pick closes the picker
        elif st == "selected" and h == "Select":
            self.staged, self.state = [self.N1, self.N2], "staged"
        elif st == "staged" and h == "chat-send-button":
            self.state = "sent"

    def long_press(self, node):
        self.calls.append(("long", self._hit(node)))
        if self.state == "list":
            self.state = "selected"


class PickerRoute(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        NEW.start()
        self.addCleanup(NEW.stop)
        self.addCleanup(self.tmp.cleanup)
        sl = unittest.mock.patch.object(mf.time, "sleep", lambda s: None)
        sl.start()
        self.addCleanup(sl.stop)

    def run_multi(self, broken=None, omit=(), bad=()):
        fx = {}
        orig = mf.make_fixture

        def spy(k, outdir, name=None, size=None):
            f = orig(k, outdir, name, size)
            fx[f["name"]] = f
            return f

        def peer(*a):
            if a[0] != "fetchmedia":
                return True, "{}"
            n = a[2][5:]
            if n in omit:
                return False, json.dumps({"ok": False, "error": "not_found"})
            return True, json.dumps({"ok": True, "path": fx[n]["path"],
                                     "sha256": "e" * 64 if n in bad else fx[n]["sha256"]})
        dev = PickerDev(self.tmp.name, broken)
        r = FakeRunner(dev, peer)
        with unittest.mock.patch.object(mf, "make_fixture", spy):
            return mf.step_send(r, "images_multi"), dev, r

    def test_ok_long_press_first_tap_second_then_select_and_send(self):
        (ok, _, note), dev, r = self.run_multi()
        self.assertTrue(ok, note)
        taps = [c for c in dev.calls if c[0] in ("tap", "long")]
        self.assertEqual(taps, [("tap", "chat-composer-attach-file"), ("tap", "attach-sheet-files"),
                                ("tap", "recent-files-browse"), ("tap", "Downloads"),
                                ("long", PickerDev.N1), ("tap", PickerDev.N2), ("tap", "Select"),
                                ("tap", "chat-send-button")])
        self.assertEqual(dev.state, "sent")
        self.assertEqual(len([c for c in dev.calls if c[0] == "push"]), 2)
        scan = [c for c in dev.calls if "scan_volume" in c]
        self.assertEqual(len(scan), 1)
        pushes = [i for i, c in enumerate(dev.calls) if c[0] == "push"]
        self.assertGreater(dev.calls.index(scan[0]), max(pushes))
        self.assertLess(dev.calls.index(scan[0]), dev.calls.index(("tap", "chat-composer-attach-file")))
        self.assertEqual([c[2] for c in r.peer_calls if c[0] == "fetchmedia"],
                         ["name:" + PickerDev.N1, "name:" + PickerDev.N2])

    def test_each_named_failure(self):
        cases = {"attach": "attach sheet did not open", "sheet": "attach sheet did not open",
                 "browse": "Browse files not found", "second": "document picker did not show " + PickerDev.N2,
                 "confirm": "picker confirm button not found", "staged": "staged files not shown",
                 "send": "send button"}
        for broken, text in cases.items():
            (ok, ev, note), dev, r = self.run_multi(broken)
            self.assertFalse(ok, broken)
            self.assertIn(text, note, broken)
            self.assertTrue(ev.endswith(".xml") and "media-send-images_multi-" in ev, (broken, ev))
            self.assertFalse([c for c in r.peer_calls if c[0] == "fetchmedia"], broken)

    def test_second_fetch_missing_and_sha_mismatch(self):
        (ok, _, note), _, _ = self.run_multi(omit=(PickerDev.N2,))
        self.assertFalse(ok)
        self.assertIn("no event named " + PickerDev.N2, note)
        (ok, _, note), _, _ = self.run_multi(bad=(PickerDev.N2,))
        self.assertFalse(ok)
        self.assertIn("sha256 mismatch for " + PickerDev.N2, note)


class Autosave(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        NEW.start()
        self.addCleanup(NEW.stop)
        self.addCleanup(self.tmp.cleanup)
        mf_sleep = unittest.mock.patch.object(mf.time, "sleep", lambda s: None)
        mf_sleep.start()
        self.addCleanup(mf_sleep.stop)

    def run_autosave(self, album_for, after_for=None):
        """album_for(fixtures) -> (listing dict, sha dict); sha dict may be switched after redact."""
        fixes = {}
        orig = mf.make_fixture

        def spy(kind, outdir, name=None):
            fx = orig(kind, outdir, name)
            fixes[kind] = fx
            return fx
        switch = mf.AFTER_REDACT_WAIT_S
        res = {}

        class Dev(FakeDev):
            redacted = False

            def adb(self, *a):
                self.calls.append(a)
                if a[:2] == ("shell", "ls"):
                    return "\n".join(res["list"].get(a[2], []))
                if a[:2] == ("shell", "sha256sum"):
                    m = res["after"] if self.redacted else res["sha"]
                    return "%s  %s" % (m.get(a[2], ""), a[2])
                return ""

        dev = Dev(self.tmp.name, [dump("RoomX", rid="chat.chat-header-room-name"),
                                  dump("Back", "Auto-save media to gallery", rid="room-settings.back")])
        for n in dev.screens[1]:
            n["checked"] = True

        def peer(*a):
            if a[0] == "redactev":
                dev.redacted = True
            return True, json.dumps({"ok": True, "event_id": "$e"})
        r = FakeRunner(dev, peer)
        # Fake clock: a sleep advances it, so the album poll reaches its deadline at once instead of
        # waiting the real AUTOSAVE_WAIT_S; both are restored when the with block ends.
        skew = [0.0]
        real_time = mf.time.time
        fake_sleep = lambda s: skew.__setitem__(0, skew[0] + s)  # noqa: E731
        fake_time = lambda: real_time() + skew[0]  # noqa: E731
        with unittest.mock.patch.object(mf, "make_fixture", spy), \
                unittest.mock.patch.object(mf.time, "sleep", fake_sleep), \
                unittest.mock.patch.object(mf.time, "time", fake_time):
            orig_send = mf._peer_send

            def send(rr, key, fx):
                if "list" not in res:
                    fixes[fx["kind"]] = fx
                    if len(fixes) == 2:
                        res.update(album_for(fixes, after_for))
                return orig_send(rr, key, fx)
            with unittest.mock.patch.object(mf, "_peer_send", send):
                return mf.step_autosave_gallery(r), dev

    @staticmethod
    def album(fixes, after_for, drop=None, bad_sha=None, gone_after=None):
        lst, sha, after = {}, {}, {}
        for k, fx in fixes.items():
            d = mf.ALBUM_DIRS[k]
            if drop != k:
                lst[d] = lst.get(d, []) + ["123_" + fx["name"]]
            sha[d + "/123_" + fx["name"]] = "0" * 64 if bad_sha == k else fx["sha256"]
            after[d + "/123_" + fx["name"]] = "" if gone_after == k else fx["sha256"]
        return {"list": lst, "sha": sha, "after": after}

    def test_ok(self):
        (ok, _, note), dev = self.run_autosave(lambda f, a: self.album(f, a))
        self.assertTrue(ok, note)
        self.assertTrue(any(c[:3] == ("shell", "pm", "grant") for c in dev.calls))

    def test_fail_video_missing_from_album(self):
        (ok, _, note), _ = self.run_autosave(lambda f, a: self.album(f, a, drop="video"))
        self.assertFalse(ok)
        self.assertIn("video file", note)
        self.assertIn("not in album", note)

    def test_fail_sha_differs(self):
        (ok, _, note), _ = self.run_autosave(lambda f, a: self.album(f, a, bad_sha="image"))
        self.assertFalse(ok)
        self.assertIn("image file in album has a different sha256", note)

    def test_fail_file_gone_after_redact(self):
        (ok, _, note), _ = self.run_autosave(lambda f, a: self.album(f, a, gone_after="image"))
        self.assertFalse(ok)
        self.assertIn("after the event was redacted", note)


class NetDev(FakeDev):
    """Phone with an app network switch: the connectivity commands the runner's s_net_cut/s_net_restore
    send flip `net_cut`; the screen shows the room, the file bubble once shared and (while a send is
    pending) the cancel control; tapping the control removes the bubble."""

    def __init__(self, outdir, bubble_name, cancel_shows=True, save_snack=None):
        super().__init__(outdir)
        self.bubble_name, self.cancel_shows, self.save_snack = bubble_name, cancel_shows, save_snack
        self.net_cut, self.shared, self.cancelled, self.saved = False, False, False, False
        self.chain = False
        self.pkg_net = True

    def adb(self, *a):
        self.calls.append(a)
        if a[:3] == ("shell", "cmd", "connectivity"):
            if a[3] == "set-chain3-enabled":
                self.chain = a[4] == "true"
            elif a[3] == "set-package-networking-enabled":
                self.pkg_net = a[4] == "true"
            elif a[3] == "get-chain3-enabled":
                return "chain3 enabled" if self.chain else "chain3 disabled"
            elif a[3] == "get-package-networking-enabled":
                return "allowed" if self.pkg_net else "blocked"
            self.net_cut = self.chain and not self.pkg_net
        if len(a) == 2 and a[0] == "shell" and a[1].startswith("content query"):
            return self.query_out
        if a[:3] == ("shell", "am", "start"):
            self.shared = True
        return ""

    def nodes(self):
        rows = [("RoomX", "")]
        if self.shared:
            rows.insert(0, ("Share to...", ""))
        if self.shared and not self.cancelled:
            rows.append((self.bubble_name, ""))
            if self.cancel_shows and self.net_cut:
                rows.append(("", lib.SEMANTICS_IDS["chat"]["cancel-upload"]))
        if self.saved and self.save_snack:
            rows.append((self.save_snack, ""))
        return screen(*[(t, rid, "im.barechat.app") for t, rid in rows])

    def tap_node(self, node):
        self.calls.append(("tap", node["text"] or node["rid"]))
        if node["rid"].endswith("cancel-upload"):
            self.cancelled = True


class ChatNetDev(NetDev):
    """Phone for the in-chat send steps: chat -> attach sheet -> recent files -> DocumentsUI -> staged ->
    sent (pending bubble, plus the cancel control while the app network is cut). `room_open=False`
    leaves the app on the chat list; `cancel_effective=False` makes the cancel tap do nothing;
    `explode_on_cancel` raises on the cancel tap."""

    def __init__(self, outdir, bubble_name, cancel_shows=True, room_open=True, cancel_effective=True,
                 explode_on_cancel=False):
        super().__init__(outdir, bubble_name, cancel_shows=cancel_shows)
        self.state, self.room_open = "chat", room_open
        self.cancel_effective, self.explode_on_cancel = cancel_effective, explode_on_cancel

    @staticmethod
    def _xml(rows):
        out = "".join('<node class="android.widget.%s" text=%s content-desc=%s resource-id=%s package="%s" '
                      'bounds="[0,%d][400,%d]"/>' % (c, quoteattr(t), quoteattr(d), quoteattr(rid), pkg,
                                                     100 + i * 100, 190 + i * 100)
                      for i, (c, t, d, rid, pkg) in enumerate(rows))
        return lib.parse_dump("<hierarchy>" + out + "</hierarchy>")

    def nodes(self):
        I, A = lib.SEMANTICS_IDS["chat"], "im.barechat.app"
        app = lambda *rows: self._xml([("Button", t, "", rid, A) for t, rid in rows])
        st = self.state
        if st == "roots":
            return self._xml([("Button", "Downloads", "", "", DOC_PKG)])
        if st == "list":
            return self._xml([("Button", self.bubble_name, "", "", DOC_PKG)])
        if st == "selected":
            return self._xml([("Button", self.bubble_name, "", "", DOC_PKG), ("Button", "Select", "", "", DOC_PKG)])
        if st == "recent":
            return app(("", I["recent-files-browse"]))
        if st == "sheet":
            return app(("", I["attach-sheet-files"]))
        if not self.room_open:
            return app(("Chats", ""))
        rows = [("Button", "", lib.N_BACK[1], "", A), ("TextView", "RoomX", "", "", A),
                ("EditText", "", "", "", A)]
        if st == "chat":
            rows.append(("Button", "", "", I["chat-composer-attach-file"], A))
            if self.shared and not self.cancelled:
                rows.append(("Button", self.bubble_name, "", "", A))
                if self.cancel_shows and self.net_cut:
                    rows.append(("Button", "", "", I["cancel-upload"], A))
        if st == "staged":
            rows += [("Button", self.bubble_name, "", "", A), ("Button", "", "", I["chat-send-button"], A)]
        return self._xml(rows)

    def tap_node(self, node):
        h = node["text"] or node["desc"] or node["rid"].split(".", 1)[-1]
        self.calls.append(("tap", node["text"] or node["rid"] or node["desc"]))
        st = self.state
        if node["rid"].endswith("cancel-upload"):
            if self.explode_on_cancel:
                raise RuntimeError("adb died")
            self.cancelled = self.cancel_effective
        elif st == "chat" and h == "chat-composer-attach-file":
            self.state = "sheet"
        elif st == "sheet":
            self.state = "recent"
        elif st == "recent":
            self.state = "roots"
        elif st == "roots":
            self.state = "list"
        elif st == "selected" and h == "Select":
            self.state = "staged"
        elif st == "staged" and h == "chat-send-button":
            self.state, self.shared = "chat", True

    def long_press(self, node):
        self.calls.append(("long", node["text"]))
        self.state = "selected"


def net_runner(dev, peer):
    import scenario as sc
    r = FakeRunner(dev, peer)
    r.net_state = lambda: sc.Runner.net_state(r)
    r.s_net_cut = lambda: sc.Runner.s_net_cut(r)
    r.s_net_restore = lambda: sc.Runner.s_net_restore(r)
    return r


class NetSteps(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        NEW.start()
        self.addCleanup(NEW.stop)
        self.addCleanup(self.tmp.cleanup)
        sl = unittest.mock.patch.object(mf.time, "sleep", lambda s: None)
        sl.start()
        self.addCleanup(sl.stop)
        self.fx = {}
        orig = mf.make_fixture

        def spy(k, outdir, name=None, size=None):
            f = orig(k, outdir, name, size)
            self.fx[f["name"]] = f
            return f
        p = unittest.mock.patch.object(mf, "make_fixture", spy)
        p.start()
        self.addCleanup(p.stop)

        def no_share(*a, **k):
            raise AssertionError("the step went through the share intent page (_share_into_room)")
        p2 = unittest.mock.patch.object(mf, "_share_into_room", no_share)
        p2.start()
        self.addCleanup(p2.stop)

    def peer_for(self, dev, found_offline=False, found_after=True, bad_sha=False, raise_on=None):
        def peer(*a):
            if a[0] != "fetchmedia":
                return True, "{}"
            n = a[2][5:]
            if raise_on and dev.net_cut == raise_on:
                raise RuntimeError("peer exploded")
            here = (found_offline if dev.net_cut else found_after) and n in self.fx
            if not here:
                return False, json.dumps({"ok": False, "error": "not_found"})
            return True, json.dumps({"ok": True, "path": "/nonexistent",
                                     "sha256": "e" * 64 if bad_sha else self.fx[n]["sha256"]})
        return peer

    def restored(self, dev):
        return ("shell", "cmd", "connectivity", "set-package-networking-enabled", "true", lib.APP_PKG) in dev.calls \
            and not dev.net_cut

    # --- offline send ---
    def offline(self, **kw):
        dev = ChatNetDev(self.tmp.name, "offline-1-media-test.pdf")
        r = net_runner(dev, self.peer_for(dev, **kw))
        return mf.step_send_offline(r), dev

    def test_offline_ok(self):
        (ok, _, note), dev = self.offline()
        self.assertTrue(ok, note)
        self.assertTrue(self.restored(dev))

    def test_offline_found_while_cut_fails(self):
        (ok, _, note), dev = self.offline(found_offline=True)
        self.assertFalse(ok)
        self.assertIn("sent while the network was cut", note)
        self.assertTrue(self.restored(dev))

    def test_offline_not_found_after_restore_fails(self):
        (ok, _, note), _ = self.offline(found_after=False)
        self.assertFalse(ok)
        self.assertIn("queued send did not go out after the network came back within 60 s", note)

    def test_offline_sha_mismatch_fails(self):
        (ok, _, note), _ = self.offline(bad_sha=True)
        self.assertFalse(ok)
        self.assertIn("sha256 mismatch", note)
        self.assertIn("e" * 64, note)

    def test_offline_network_restored_when_step_raises(self):
        dev = ChatNetDev(self.tmp.name, "offline-1-media-test.pdf")
        r = net_runner(dev, self.peer_for(dev, raise_on=True))
        with self.assertRaises(RuntimeError):
            mf.step_send_offline(r)
        self.assertTrue(self.restored(dev))

    # --- cancel upload ---
    def cancel(self, cancel_shows=True, **kw):
        dev = ChatNetDev(self.tmp.name, "cancel-1-media-test.pdf", cancel_shows=cancel_shows)
        r = net_runner(dev, self.peer_for(dev, found_after=kw.pop("found_after", False), **kw))
        return mf.step_cancel_upload(r), dev

    def test_cancel_ok(self):
        (ok, _, note), dev = self.cancel()
        self.assertTrue(ok, note)
        self.assertIn(("tap", "chat.cancel-upload"), dev.calls)
        self.assertTrue(self.restored(dev))

    def test_cancel_control_never_shown_fails(self):
        (ok, _, note), dev = self.cancel(cancel_shows=False)
        self.assertFalse(ok)
        self.assertIn("chat.cancel-upload", note)
        self.assertTrue(self.restored(dev))

    def test_cancel_peer_finds_it_fails(self):
        (ok, _, note), dev = self.cancel(found_after=True)
        self.assertFalse(ok)
        self.assertIn("cancelled upload reached the room", note)
        self.assertTrue(self.restored(dev))

    def test_cancel_bubble_still_on_screen_fails(self):
        dev = ChatNetDev(self.tmp.name, "cancel-1-media-test.pdf", cancel_effective=False)  # the tap does nothing
        r = net_runner(dev, self.peer_for(dev, found_after=False))
        ok, _, note = mf.step_cancel_upload(r)
        self.assertFalse(ok)
        self.assertIn("still on the screen", note)

    def test_cancel_network_restored_when_step_raises(self):
        dev = ChatNetDev(self.tmp.name, "cancel-1-media-test.pdf", explode_on_cancel=True)
        r = net_runner(dev, self.peer_for(dev))
        with self.assertRaises(RuntimeError):
            mf.step_cancel_upload(r)
        self.assertTrue(self.restored(dev))

    def test_cut_not_in_effect_fails_and_still_restores(self):
        dev = ChatNetDev(self.tmp.name, "cancel-1-media-test.pdf")
        r = net_runner(dev, self.peer_for(dev))
        r.s_net_cut = lambda: (False, "net-cut.xml", "chain3=None package_allowed=True")
        ok, _, note = mf.step_cancel_upload(r)
        self.assertFalse(ok)
        self.assertIn("app network was not cut", note)
        self.assertTrue(self.restored(dev))

    def test_offline_sends_through_attach_picker_and_pending_bubble_seen(self):
        (ok, _, note), dev = self.offline()
        self.assertTrue(ok, note)
        taps = [c[1] for c in dev.calls if c[0] == "tap"]
        for k in ("chat-composer-attach-file", "attach-sheet-files", "recent-files-browse", "chat-send-button"):
            self.assertIn("chat." + k, taps)
        self.assertEqual(dev.state, "chat")

    def test_offline_peer_never_gets_it_says_did_not_go_out(self):
        (ok, _, note), _ = self.offline(found_after=False)
        self.assertFalse(ok)
        self.assertIn("did not go out", note)

    def test_offline_fails_when_room_not_open_and_nothing_sent(self):
        dev = ChatNetDev(self.tmp.name, "offline-1-media-test.pdf", room_open=False)
        r = net_runner(dev, self.peer_for(dev))
        ok, _, note = mf.step_send_offline(r)
        self.assertFalse(ok)
        self.assertIn("not open", note)
        self.assertNotIn(("tap", "chat-send-button"), dev.calls)

    def test_offline_no_pending_bubble_fails(self):
        class Dev(ChatNetDev):
            def nodes(s):
                ns = ChatNetDev.nodes(s)
                return [n for n in ns if s.bubble_name not in n["text"]] if s.state == "chat" else ns
        dev = Dev(self.tmp.name, "offline-1-media-test.pdf")
        r = net_runner(dev, self.peer_for(dev))
        ok, _, note = mf.step_send_offline(r)
        self.assertFalse(ok)
        self.assertIn("pending bubble", note)
        self.assertTrue(self.restored(dev))

    def test_cancel_control_absent_names_key_and_nearby_texts(self):
        (ok, _, note), _ = self.cancel(cancel_shows=False)
        self.assertFalse(ok)
        self.assertIn("chat.cancel-upload", note)
        self.assertIn("cancel-1-media-test.pdf", note)

    def test_cancel_tapped_and_app_left_in_room(self):
        (ok, _, note), dev = self.cancel()
        self.assertTrue(ok, note)
        self.assertIn(("tap", "chat.cancel-upload"), dev.calls)
        self.assertTrue(lib.is_room_open(dev.nodes()))

    def test_cancel_never_calls_share_page(self):
        (ok, _, note), dev = self.cancel()
        self.assertTrue(ok, note)
        self.assertFalse([c for c in dev.calls if c[:3] == ("shell", "am", "start")])

    def test_step_fails_when_app_left_outside_room(self):
        class Dev(ChatNetDev):
            def tap_node(s, node):
                ChatNetDev.tap_node(s, node)
                if s.cancelled:
                    s.room_open = False
        dev = Dev(self.tmp.name, "cancel-1-media-test.pdf")
        r = net_runner(dev, self.peer_for(dev, found_after=False))
        ok, _, note = mf.step_cancel_upload(r)
        self.assertFalse(ok)
        self.assertIn("not left in the room", note)

    def test_restore_failure_is_reported(self):
        dev = ChatNetDev(self.tmp.name, "offline-1-media-test.pdf")
        r = net_runner(dev, self.peer_for(dev))
        r.s_net_restore = lambda: (False, "net-restored.xml", "chain3=True package_allowed=False")
        ok, _, note = mf.step_send_offline(r)
        self.assertFalse(ok)
        self.assertIn("not restored", note)


class SavedSha(unittest.TestCase):
    NAME = "saved-1-отчёт-тест.pdf"
    SAVED = "/sdcard/Android/data/" + lib.APP_PKG + "/files/Download/saved-1-_____-____.pdf"

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        NEW.start()
        self.addCleanup(NEW.stop)
        self.addCleanup(self.tmp.cleanup)
        sl = unittest.mock.patch.object(mf.time, "sleep", lambda s: None)
        sl.start()
        self.addCleanup(sl.stop)

    def run_saved(self, snack=True, device_sha=None, menu=True, entry=True, cat_bytes=False):
        fx = {}
        fx_bytes = []
        orig = mf.make_fixture

        def spy(k, outdir, name=None, size=None):
            f = orig(k, outdir, name, size)
            fx.update(f)
            if cat_bytes:
                with open(f["path"], "rb") as fh:
                    fx_bytes.append(fh.read())
            return f

        class Dev(NetDev):
            def adb(s, *a, **k):
                if a[:2] == ("exec-out", "cat"):
                    return fx_bytes[0] if fx_bytes else b""
                if a[:2] == ("shell", "sha256sum"):
                    s.calls.append(a)
                    return "%s  %s" % (device_sha(fx) if device_sha else "", a[2]) if device_sha else ""
                return NetDev.adb(s, *a)
        dev = Dev(self.tmp.name, self.NAME, save_snack=("Saved to " + self.SAVED) if snack else None)
        dev.shared = True
        r = FakeRunner(dev)
        r.open_menu_for = lambda text: dev.nodes() if menu else None
        r.menu_item = lambda needles: ({"text": "Save file", "desc": "", "rid": "", "bounds": (0, 0, 9, 9)}
                                       if entry else None)
        dev.tap_node = lambda node: setattr(dev, "saved", True)
        with unittest.mock.patch.object(mf, "make_fixture", spy):
            return mf.step_recv_saved_sha(r), dev, r

    def test_ok(self):
        (ok, _, note), dev, r = self.run_saved(device_sha=lambda fx: fx["sha256"])
        self.assertTrue(ok, note)
        self.assertEqual(r.peer_calls[0][:2], ("sendfile", "enc"))
        self.assertIn(("shell", "sha256sum", self.SAVED), dev.calls)

    def test_no_confirmation_fails(self):
        (ok, _, note), _, _ = self.run_saved(snack=False, device_sha=lambda fx: fx["sha256"])
        self.assertFalse(ok)
        self.assertIn("saved file not found", note)

    def test_file_missing_at_path_fails(self):
        (ok, _, note), _, _ = self.run_saved(device_sha=None)
        self.assertFalse(ok)
        self.assertIn("'Saved to " + self.SAVED + "' but the file is not readable", note)
        self.assertIn("sha256sum printed nothing", note)

    def test_shell_sha_empty_but_cat_works_is_ok(self):
        (ok, _, note), _, _ = self.run_saved(device_sha=None, cat_bytes=True)
        self.assertTrue(ok, note)

    def test_sha_mismatch_fails(self):
        (ok, _, note), _, _ = self.run_saved(device_sha=lambda fx: "d" * 64)
        self.assertFalse(ok)
        self.assertIn("d" * 64, note)
        self.assertIn("sha256 mismatch", note)

    def test_sha_mismatch_note_carries_the_device_bytes_facts(self):
        # The 05.12 run failed with two hashes and nothing else. The note must now say what the
        # device file is: its own exec-out read (sha256, size, head bytes) and the re-read.
        (ok, _, note), dev, _ = self.run_saved(device_sha=lambda fx: "d" * 64, cat_bytes=True)
        self.assertFalse(ok)
        self.assertIn("exec-out cat sha256", note)
        self.assertIn("differs from the shell sha256sum", note)
        self.assertIn("310 bytes vs 310 sent", note)
        self.assertIn("first 32 bytes 255044462d312e340a", note)  # %PDF-1.4\n
        self.assertIn("second read after pause equals the first", note)
        self.assertTrue(os.path.exists(os.path.join(self.tmp.name, "media-saved-device-file.bin")))

    def test_public_downloads_path_is_accepted(self):
        # The app now saves to Download/BareChat in the public collection; the step takes the path
        # from the "Saved to" confirmation, whatever it is.
        old = self.SAVED
        self.SAVED = "/storage/emulated/0/Download/BareChat/saved-1-_____-____.pdf"
        try:
            (ok, _, note), dev, _ = self.run_saved(device_sha=lambda fx: fx["sha256"])
        finally:
            self.SAVED = old
        self.assertTrue(ok, note)
        self.assertIn("/storage/emulated/0/Download/BareChat/", note)

    def test_no_menu_entry_fails(self):
        (ok, _, note), _, _ = self.run_saved(entry=False)
        self.assertFalse(ok)
        self.assertIn("Save file", note)


class PlanSwitch(unittest.TestCase):
    def plan(self, env):
        import scenario
        s = scenario.Runner.__new__(scenario.Runner)
        s.peer_env = env
        s.rooms = {}
        return [p["name"] for p in scenario.Runner.plan(s)]

    def test_on_by_default_off_with_zero_bad_value_refused(self):
        self.assertTrue([n for n in self.plan({}) if n.startswith("media_")])
        with self.assertRaises(SystemExit) as cm:
            self.plan({"SCENARIO_MEDIA": "yes"})
        self.assertIn("SCENARIO_MEDIA", str(cm.exception))
        off = self.plan({"SCENARIO_MEDIA": "0"})
        self.assertFalse([n for n in off if n.startswith("media_")])
        on = self.plan({})
        self.assertEqual(on, self.plan({"SCENARIO_MEDIA": "1"}))
        self.assertFalse([n for n in off if n.startswith("media_")])
        media = [n for n in on if n.startswith("media_")]
        self.assertEqual([n for n in media if n.startswith("media_recv_")], ["media_recv_" + k for k in mf.KINDS + mf.LARGE_KINDS])
        self.assertIn("media_autosave_gallery", media)
        for extra in ("media_offline_send", "media_cancel_upload", "media_saved_file_sha"):
            self.assertIn(extra, media)
            self.assertNotIn(extra, off)
        self.assertEqual(on.index(media[0]), on.index("delete_message_both_sides") + 1)
        self.assertEqual([n for n in on if not n.startswith("media_")], off)
        self.assertEqual([n for n in media if n.startswith("media_send_")],
                         ["media_send_" + k for k in mf.SEND_KINDS + mf.APP_SEND_KINDS + mf.LARGE_KINDS])
        self.assertEqual(mf.APP_SEND_KINDS, ["voice", "video_note", "sticker"])
        self.assertEqual(mf.SEND_KINDS, ["file", "archive", "nonlatin", "image", "image_exif", "images_multi", "video"])

    def test_large_steps_default_on_zero_turns_off(self):
        d = self.plan({})
        self.assertIn("media_recv_file_large", d)
        self.assertIn("media_send_file_large", d)
        self.assertFalse([n for n in self.plan({"SCENARIO_MEDIA_LARGE": "0"}) if "file_large" in n])
        self.assertTrue([n for n in self.plan({"SCENARIO_MEDIA_LARGE": "0"}) if n.startswith("media_")])
        self.assertFalse([n for n in self.plan({"SCENARIO_MEDIA": "0"}) if n.startswith("media_")])
        self.assertFalse([n for n in self.plan({"SCENARIO_MEDIA": "0", "SCENARIO_MEDIA_LARGE": "1"}) if n.startswith("media_")])
        self.assertIn("media_send_file_large", self.plan({"SCENARIO_MEDIA_LARGE": "1"}))
        with self.assertRaises(SystemExit):
            self.plan({"SCENARIO_MEDIA_LARGE": "yes"})


class DeviceShaWhy(unittest.TestCase):
    """device_sha_why must never hash a shell error message as if it were the file."""

    class Dev:
        def __init__(self, sha_rc, sha_out, cat_out, full=True):
            self.sha_rc, self.sha_out, self.cat_out = sha_rc, sha_out, cat_out
            if full:
                self.adb_full = self._full

        def _full(self, *a):
            return self.sha_rc, self.sha_out, ""

        def adb(self, *a, **k):
            if a[:2] == ("exec-out", "cat"):
                return self.cat_out
            return self.sha_out

    def test_permission_denied_cat_output_is_a_reason_not_a_hash(self):
        msg = b"cat: /x: Permission denied\n"
        for full in (True, False):
            sha, why = mf.device_sha_why(self.Dev(1, "", msg, full), "/x")
            self.assertEqual(sha, "", full)
            self.assertIn("Permission denied", why)
            self.assertNotEqual(sha, hashlib.sha256(msg).hexdigest())

    def test_no_such_file_cat_output_is_a_reason(self):
        sha, why = mf.device_sha_why(self.Dev(1, "", b"cat: /x: No such file or directory\n"), "/x")
        self.assertEqual(sha, "")
        self.assertIn("No such file or directory", why)

    def test_nonzero_rc_sha256sum_output_is_not_a_hash(self):
        sha, why = mf.device_sha_why(self.Dev(1, "sha256sum: /x: Permission denied\n", b""), "/x")
        self.assertEqual(sha, "")
        self.assertIn("rc=1", why)

    def test_real_bytes_and_real_sha_still_hash(self):
        good = "a" * 64
        self.assertEqual(mf.device_sha_why(self.Dev(0, good + "  /x\n", b""), "/x"), (good, ""))
        data = b"%PDF-1.4\ncat: not an error, just content\n"
        self.assertEqual(mf.device_sha_why(self.Dev(1, "", data), "/x"),
                         (hashlib.sha256(data).hexdigest(), ""))




# --- app-originated voice / video note / sticker ---------------------------------------------------
def tree(*rows):
    """rows: (rid, text, desc, pkg). A dump whose nodes carry resource-id and package."""
    xml = "".join('<node class="android.widget.Button" text=%s content-desc=%s resource-id=%s package=%s '
                  'bounds="[0,%d][400,%d]"/>' % (quoteattr(t), quoteattr(d), quoteattr(rid), quoteattr(pkg),
                                                100 + i * 100, 190 + i * 100)
                  for i, (rid, t, d, pkg) in enumerate(rows))
    return lib.parse_dump("<hierarchy>" + xml + "</hierarchy>")


APP = lib.APP_PKG
CAM = "com.android.camera2"
CHAT_IDS = lib.SEMANTICS_IDS["chat"]
SM_IDS = lib.SEMANTICS_IDS["sticker-manager"]
REC = lib.arb_strings(["chatInputRecordVoiceTooltip"])[-1]
STOP = lib.arb_strings(["chatInputStopRecordingTooltip"])[-1]


class ScreenDev(FakeDev):
    """Screens advance when a node is tapped: `on_tap` maps the tapped rid/desc to the next screen index."""

    def __init__(self, outdir, screens, on_tap):
        super().__init__(outdir, screens)
        self.on_tap, self.cur = on_tap, 0

    def nodes(self):
        return self.screens[self.cur]

    def tap_node(self, node):
        super().tap_node(node)
        key = node["rid"].split("/")[-1] or node["text"] or node["desc"]
        self.cur = self.on_tap.get(key, self.cur)

    def long_press(self, node):
        self.calls.append(("long", node["text"] or node["desc"]))
        self.cur = self.on_tap.get("LONG", self.cur)


class AppSend(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        for p in (unittest.mock.patch.object(mf.time, "sleep", lambda s: None),
                  unittest.mock.patch.object(mf.core, "mime_of", self.fake_mime),  # check_app_media lives in media_core
                  unittest.mock.patch.object(mf, "UI_WAIT_S", 0.05),
                  unittest.mock.patch.object(mf, "STICKER_TILE_WAIT_S", 0.05),
                  unittest.mock.patch.object(mf.core, "image_size", lambda p: (512, 512))):
            p.start()
            self.addCleanup(p.stop)
        self.mime = {}

    def fake_mime(self, path):
        return self.mime.get("m", "")

    def runner(self, dev, answer, mime):
        self.mime["m"] = mime
        r = FakeRunner(dev, lambda *a: (True, json.dumps(answer(a))) if a[0] == "fetchapp" else (True, "{}"))
        r.dev.outdir = self.tmp.name
        return r

    # --- voice ---
    def voice_dev(self, with_button=True, starts=True):
        chat = tree((CHAT_IDS["chat-send-button"], "", REC, APP)) if with_button else tree(("", "other", "", APP))
        rec = tree((CHAT_IDS["chat-send-button"], "", STOP, APP))
        return ScreenDev(self.tmp.name, [chat, rec if starts else chat], {CHAT_IDS["chat-send-button"]: 1})

    GOOD_VOICE = lambda self, a: {"ok": True, "msgtype": "m.audio", "voice": True, "size": 9000, "name": "v.m4a"}

    def test_voice_ok(self):
        dev = self.voice_dev()
        r = self.runner(dev, self.GOOD_VOICE, "audio/mp4")
        ok, _, note = mf.step_send_voice(r)
        self.assertTrue(ok, note)
        self.assertEqual([c for c in dev.calls if c[0] == "tap"], [("tap", REC), ("tap", STOP)])
        self.assertEqual(r.peer_calls[0][:3], ("fetchapp", "enc", "voice"))

    def test_voice_control_not_found(self):
        dev = self.voice_dev(with_button=False)
        r = self.runner(dev, self.GOOD_VOICE, "audio/mp4")
        r.open_room = lambda n: dev.nodes()
        ok, _, note = mf.step_send_voice(r)
        self.assertFalse(ok)
        self.assertIn("record button not found", note)
        self.assertFalse(r.peer_calls)

    def test_voice_recording_never_starts(self):
        dev = self.voice_dev(starts=False)
        ok, _, note = mf.step_send_voice(self.runner(dev, self.GOOD_VOICE, "audio/mp4"))
        self.assertFalse(ok)
        self.assertIn("recording did not start", note)

    def test_voice_no_event_at_peer(self):
        r = self.runner(self.voice_dev(), lambda a: {"ok": False, "error": "not_found"}, "audio/mp4")
        ok, _, note = mf.step_send_voice(r)
        self.assertFalse(ok)
        self.assertIn("peer saw no voice message from the app within %d s" % mf.FETCH_WAIT_S, note)

    def test_voice_wrong_type_and_mime(self):
        bad_type = lambda a: {"ok": True, "msgtype": "m.file", "voice": False, "size": 9, "name": "v"}
        ok, _, note = mf.step_send_voice(self.runner(self.voice_dev(), bad_type, "audio/mp4"))
        self.assertFalse(ok)
        self.assertIn("expected m.audio", note)
        no_flag = lambda a: {"ok": True, "msgtype": "m.audio", "voice": False, "size": 9, "name": "v"}
        ok, _, note = mf.step_send_voice(self.runner(self.voice_dev(), no_flag, "audio/mp4"))
        self.assertIn("no voice flag", note)
        ok, _, note = mf.step_send_voice(self.runner(self.voice_dev(), self.GOOD_VOICE, "image/png"))
        self.assertFalse(ok)
        self.assertIn("mime of the downloaded voice is 'image/png'", note)
        empty = lambda a: {"ok": True, "msgtype": "m.audio", "voice": True, "size": 0, "name": "v"}
        ok, _, note = mf.step_send_voice(self.runner(self.voice_dev(), empty, "audio/mp4"))
        self.assertIn("empty", note)

    # --- video note ---
    def note_dev(self, tile=True, shutter=True, done=True):
        chat = tree((CHAT_IDS["chat-composer-attach-file"], "", "Attach", APP))
        sheet = tree((CHAT_IDS["attach-video-note"], "", "Video message", APP)) if tile else tree(("", "x", "", APP))
        cam = tree((CAM + ":id/shutter_button", "", "Shutter", CAM)) if shutter else tree(("", "x", "", CAM))
        rev = tree((CAM + ":id/done_button", "", "Done", CAM)) if done else tree(("", "x", "", CAM))
        return ScreenDev(self.tmp.name, [chat, sheet, cam, rev, chat],
                         {CHAT_IDS["chat-composer-attach-file"]: 1, CHAT_IDS["attach-video-note"]: 2,
                          "shutter_button": 3, "done_button": 4})

    GOOD_NOTE = lambda self, a: {"ok": True, "msgtype": "m.video", "video_note": True, "size": 5000, "name": "n.mp4"}

    def test_video_note_ok(self):
        dev = self.note_dev()
        r = self.runner(dev, self.GOOD_NOTE, "video/mp4")
        ok, _, note = mf.step_send_video_note(r)
        self.assertTrue(ok, note)
        self.assertEqual([c[1] for c in dev.calls if c[0] == "tap"],
                         ["Attach", "Video message", "Shutter", "Shutter", "Done"])
        self.assertEqual(r.peer_calls[0][:3], ("fetchapp", "enc", "video_note"))

    def test_video_note_control_not_found(self):
        for kw, text in (({"tile": False}, "video note control not found"), ({"shutter": False}, "camera did not open"),
                         ({"done": False}, "no accept button")):
            ok, _, note = mf.step_send_video_note(self.runner(self.note_dev(**kw), self.GOOD_NOTE, "video/mp4"))
            self.assertFalse(ok, kw)
            self.assertIn(text, note)

    def test_video_note_no_event_and_wrong_type_mime(self):
        r = self.runner(self.note_dev(), lambda a: {"ok": False, "error": "not_found"}, "video/mp4")
        ok, _, note = mf.step_send_video_note(r)
        self.assertFalse(ok)
        self.assertIn("peer saw no video note from the app", note)
        plain = lambda a: {"ok": True, "msgtype": "m.video", "video_note": False, "size": 5, "name": "n.mp4"}
        ok, _, note = mf.step_send_video_note(self.runner(self.note_dev(), plain, "video/mp4"))
        self.assertIn("no video-note flag", note)
        ok, _, note = mf.step_send_video_note(self.runner(self.note_dev(), self.GOOD_NOTE, "audio/ogg"))
        self.assertFalse(ok)
        self.assertIn("mime of the downloaded video_note is 'audio/ogg'", note)

    # --- sticker ---
    def sticker_dev(self, missing=None, dup=False):
        dc = "com.google.android.documentsui"
        chat = tree((CHAT_IDS["chat-composer-emoji-stickers"], "", "Emoji and stickers", APP))
        menu = tree((CHAT_IDS["chat-composer-sticker-entry"], "Stickers", "", APP))
        sheet = tree((SM_IDS["import-photos"], "", "photos", APP))
        picker = tree(("", "Downloads", "", dc), ("", "send-1-media-sticker.png", "", dc))
        picked = tree(("com.google.android.documentsui:id/action_menu_select", "Select", "", dc),
                      ("", "send-1-media-sticker.png", "", dc))
        name = tree(("", "Ok", "", APP))
        if dup:
            dupe = tree(("", "Skip all", "", APP), ("", "Replace", "", APP))
        bg = tree(("", "Skip all", "", APP), ("", "Skip", "", APP))
        tiles = tree((SM_IDS["sticker-tile"], "", "Send sticker send-1-media-sticker.png", APP))
        scr = [chat, menu, sheet, picker, picked, name, bg, tiles, chat]
        on = {CHAT_IDS["chat-composer-emoji-stickers"]: 1, CHAT_IDS["chat-composer-sticker-entry"]: 2,
              SM_IDS["import-photos"]: 3, "Downloads": 3, "LONG": 4, "action_menu_select": 5, "Ok": 6, "Skip": 7,
              SM_IDS["sticker-tile"]: 8}
        if dup:
            scr.append(dupe)
            on["Ok"] = 9
            on["Replace"] = 6
        if missing:
            del on[missing]
        return ScreenDev(self.tmp.name, scr, on)

    def sticker_answer(self, sha=None, msgtype="m.sticker"):
        fx = {}

        def make(a):
            return {"ok": True, "msgtype": msgtype, "size": 100, "name": "s.png",
                    "sha256": sha or fx["sha"], "video_note": False, "voice": False}
        return make, fx

    def run_sticker(self, dev, **kw):
        answer, fx = self.sticker_answer(**kw)
        r = self.runner(dev, answer, "image/png")
        orig = mf.make_fixture

        def spy(*a, **k):
            f = orig(*a, **k)
            fx["sha"] = f["sha256"]
            return f
        with unittest.mock.patch.object(mf, "make_fixture", spy):
            return mf.step_send_sticker(r), dev, r

    def test_sticker_ok(self):
        (ok, _, note), dev, r = self.run_sticker(self.sticker_dev())
        self.assertTrue(ok, note)
        self.assertEqual([c for c in dev.calls if c[0] == "long"], [("long", "send-1-media-sticker.png")])
        self.assertEqual(r.peer_calls[0][:3], ("fetchapp", "enc", "sticker"))
        self.assertTrue(any(c[0] == "push" for c in dev.calls))

    def test_sticker_duplicate_pack_replaced(self):
        (ok, _, note), _, _ = self.run_sticker(self.sticker_dev(dup=True))
        self.assertTrue(ok, note)

    def test_name_dialog_ok_matched_by_label(self):
        # the real pack-name dialog exposes Ok as content-desc with an empty text
        self.assertIsNotNone(mf._ok_button(dump("Назовите этот набор стикеров", "Отмена", "Ok")))
        self.assertIsNone(mf._ok_button(dump("Назовите этот набор стикеров", "Отмена")))

    def test_sticker_control_not_found(self):
        dev = self.sticker_dev()
        dev.screens[0] = tree(("", "nothing", "", APP))
        (ok, _, note), _, r = self.run_sticker(dev)
        self.assertFalse(ok)
        self.assertIn("sticker control not found", note)
        self.assertFalse(r.peer_calls)
        for idx, text in ((1, "emoji/stickers menu"), (2, "sticker sheet did not open")):
            dev = self.sticker_dev()
            dev.screens[idx] = tree(("", "nothing", "", APP))
            (ok, _, note), _, r = self.run_sticker(dev)
            self.assertFalse(ok, idx)
            self.assertIn(text, note)
            self.assertFalse(r.peer_calls)

    def test_sticker_tile_not_found(self):
        dev = self.sticker_dev()
        dev.screens[7] = tree((SM_IDS["sticker-tile"], "", "Send sticker other.png", APP))
        with unittest.mock.patch.object(mf.lib, "poll_until", lambda f, p, *a, **k: (f(), False)):
            (ok, _, note), _, r = self.run_sticker(dev)
        self.assertFalse(ok)
        self.assertIn("imported sticker tile not found", note)
        self.assertFalse(r.peer_calls)

    def test_sticker_no_event_wrong_type_wrong_sha(self):
        answer = lambda a: {"ok": False, "error": "not_found"}
        r = self.runner(self.sticker_dev(), answer, "image/png")
        ok, _, note = mf.step_send_sticker(r)
        self.assertFalse(ok)
        self.assertIn("peer saw no sticker from the app", note)
        (ok, _, note), _, _ = self.run_sticker(self.sticker_dev(), msgtype="m.image")
        self.assertIn("expected m.sticker", note)
        (ok, _, note), _, _ = self.run_sticker(self.sticker_dev(), sha="a" * 64)
        self.assertFalse(ok)
        self.assertIn("sticker sha256 mismatch", note)
        self.mime["m"] = "application/pdf"
        answer, fx = self.sticker_answer(sha="a" * 64)
        r = self.runner(self.sticker_dev(), answer, "application/pdf")
        ok, _, note = mf.step_send_sticker(r)
        self.assertIn("mime of the downloaded sticker is 'application/pdf'", note)

    # --- video note: the camera app dies on this emulator (real logcat of run 262040815d28) ---
    def crash_dev(self, crash=True, launch=True):
        here = os.path.dirname(os.path.abspath(__file__))
        rd = lambda n: open(os.path.join(here, "testdata", n), encoding="utf-8").read()
        logs = {"crash": rd("camera-crash-real.log") if crash else "",
                "main": rd("camera-launch-real.log") if launch else ""}
        dev = self.note_dev(shutter=False)

        def adb(*a):
            dev.calls.append(a)
            if a[:2] == ("shell", "date"):
                return "12-05 17:38:44.000\n"
            if a[:2] == ("logcat", "-d"):
                return logs["crash"] if "crash" in a else logs["main"]
            return ""
        dev.adb = adb
        return dev

    def test_video_note_camera_crash_after_app_launch_is_a_named_skip(self):
        r = self.runner(self.crash_dev(), self.GOOD_NOTE, "video/mp4")
        ok, _, note = mf.step_send_video_note(r)
        self.assertTrue(ok)
        self.assertTrue(note.startswith(mf.lib.SKIP_MARK), note)
        self.assertIn("org.lineageos.aperture crashed", note)
        self.assertIn("The selected camera does not support the enabled use cases", note)
        self.assertIn("NOT exercised", note)
        self.assertFalse(r.peer_calls)

    def test_video_note_no_camera_crash_stays_a_failure(self):
        for kw in ({"crash": False}, {"launch": False}):
            ok, _, note = mf.step_send_video_note(self.runner(self.crash_dev(**kw), self.GOOD_NOTE, "video/mp4"))
            self.assertFalse(ok, kw)
            self.assertIn("camera did not open", note)

    # --- sticker through the gallery picker (ACTION_PICK resolved to Glimpse) ---
    def gallery_dev(self, album_ok=True, closes=True):
        gl = "org.lineageos.glimpse"
        base = self.sticker_dev()
        chat, menu, sheet, _, _, name, bg, tiles, _ = base.screens[:9]
        albums = tree(("", "Download", "", gl), ("", "bc_scn_1" if album_ok else "other", "", gl))
        grid = tree(("", "", "", gl))
        grid[0]["cls"], grid[0]["bounds"] = "ImageView", (0, 100, 200, 300)
        scr = [chat, menu, sheet, albums, grid, name, bg, tiles, chat]
        on = {CHAT_IDS["chat-composer-emoji-stickers"]: 1, CHAT_IDS["chat-composer-sticker-entry"]: 2,
              SM_IDS["import-photos"]: 3, "bc_scn_1": 4, "Ok": 6, "Skip": 7, SM_IDS["sticker-tile"]: 8}
        if closes:
            on[""] = 5  # tapping the thumbnail (no text, no id) leaves the picker for the name dialog
        return ScreenDev(self.tmp.name, scr, on)

    def test_sticker_gallery_picker_album_then_thumbnail(self):
        (ok, _, note), dev, r = self.run_sticker(self.gallery_dev())
        self.assertTrue(ok, note)
        self.assertEqual([c for c in dev.calls if c[0] == "long"], [])
        pushes = [c for c in dev.calls if c[0] == "push"]
        self.assertTrue(any("/sdcard/Pictures/bc_scn_1/send-1-media-sticker.png" in c[2] for c in pushes), pushes)
        self.assertEqual(r.peer_calls[0][:3], ("fetchapp", "enc", "sticker"))

    def real_album_dev(self):
        """The album screen as the emulator's Glimpse really shows it (05.12 run): 88 px thumbnail
        with its own resource id, the album name as the toolbar title."""
        dev = self.gallery_dev(closes=False)
        here = os.path.dirname(os.path.abspath(__file__))
        with open(os.path.join(here, "testdata", "gallery-album-real.xml"), encoding="utf-8") as f:
            dev.screens[4] = lib.parse_dump(f.read())
        dev.on_tap["thumbnailImageView"] = 5
        return dev

    def test_sticker_real_glimpse_album_screen_picks_the_thumbnail(self):
        (ok, _, note), dev, r = self.run_sticker(self.real_album_dev())
        self.assertTrue(ok, note)
        self.assertEqual(r.peer_calls[0][:3], ("fetchapp", "enc", "sticker"))

    def test_real_album_screen_title_is_not_the_album_tile(self):
        ns = self.real_album_dev().screens[4]
        self.assertFalse(mf._album_tile_shown(ns, "bc_scn_1"))
        self.assertEqual(mf._gallery_thumbnail(ns)["bounds"], (12, 237, 100, 325))
        albums = self.gallery_dev().screens[3]
        self.assertTrue(mf._album_tile_shown(albums, "bc_scn_1"))

    def test_sticker_gallery_picker_failures_are_named(self):
        (ok, _, note), _, r = self.run_sticker(self.gallery_dev(album_ok=False))
        self.assertFalse(ok)
        self.assertIn("gallery picker has no album bc_scn_1", note)
        self.assertFalse(r.peer_calls)
        (ok, _, note), _, r = self.run_sticker(self.gallery_dev(closes=False))
        self.assertFalse(ok)
        self.assertIn("gallery picker did not close after picking", note)

    def test_sticker_no_picker_at_all_names_both(self):
        dev = self.sticker_dev()
        dev.screens[3] = tree(("", "nothing", "", APP))
        (ok, _, note), _, _ = self.run_sticker(dev)
        self.assertFalse(ok)
        self.assertIn("photo picker did not open", note)
        self.assertIn("org.lineageos.glimpse", note)


class PollAppMedia(unittest.TestCase):
    """Peer side of fetchapp: which event is taken for the app's voice / video note / sticker."""

    def run_poll(self, kind, events, answers, wait_s=3):
        t = [0.0]
        fetched = []

        def fetch(eid):
            fetched.append(eid)
            return answers.get(eid, {"ok": False, "error": "not_media"})
        res = mf.poll_app_media(lambda: events, fetch, kind, wait_s, "peer",
                                now=lambda: t[0], sleep=lambda s: t.__setitem__(0, t[0] + 1))
        return res, fetched

    EV = [{"event_id": "$old", "sender": "@phone:s"}, {"event_id": "$mine", "sender": "@peer:s"},
          {"event_id": "$new", "sender": "@phone:s"}, {"event_id": "local", "sender": "@phone:s"}]

    def test_picks_matching_kind_from_app_only(self):
        ans = {"$old": {"ok": True, "msgtype": "m.audio", "voice": True},
               "$mine": {"ok": True, "msgtype": "m.audio", "voice": True},
               "$new": {"ok": True, "msgtype": "m.video", "video_note": False}}
        res, fetched = self.run_poll("voice", self.EV, ans)
        self.assertEqual(res, ans["$old"])
        self.assertNotIn("$mine", fetched)
        self.assertNotIn("local", fetched)

    def test_voice_without_the_flag_is_named_in_the_verdict(self):
        """Run 262040815d28: the app's m.audio carried org.matrix.msc3245.voice_message, the console
        reads org.matrix.msc3245.voice, so fetch-media said voice=False and the step said only
        not_found. The verdict now names what the newest app media event was."""
        res, _ = self.run_poll("voice", self.EV, {"$new": {"ok": True, "msgtype": "m.audio", "voice": False}})
        self.assertEqual(res["error"], "not_found")
        self.assertIn("m.audio voice=False", res["last_error"])

    def test_each_kind_needs_its_flag(self):
        plain_video = {"ok": True, "msgtype": "m.video", "video_note": False}
        res, _ = self.run_poll("video_note", self.EV, {"$new": plain_video})
        self.assertEqual(res["error"], "not_found")
        res, _ = self.run_poll("video_note", self.EV, {"$new": dict(plain_video, video_note=True)})
        self.assertTrue(res["ok"])
        res, _ = self.run_poll("sticker", self.EV, {"$new": {"ok": True, "msgtype": "m.image"}})
        self.assertFalse(res["ok"])
        res, _ = self.run_poll("sticker", self.EV, {"$new": {"ok": True, "msgtype": "m.sticker"}})
        self.assertTrue(res["ok"])

    def test_not_found_is_bounded_and_reports_last_error(self):
        res, _ = self.run_poll("voice", self.EV, {"$new": {"ok": False, "error": "undecryptable"}}, wait_s=2)
        self.assertEqual(res, {"ok": False, "error": "not_found", "last_error": "undecryptable"})

    def test_media_event_of_other_kind_is_not_fetched_again(self):
        _, fetched = self.run_poll("voice", self.EV, {"$new": {"ok": True, "msgtype": "m.image"}}, wait_s=4)
        self.assertEqual(fetched.count("$new"), 1)


if __name__ == "__main__":
    unittest.main()


class PickerConfirmTest(unittest.TestCase):
    """The multi-select picker's confirm button is found on a Russian device (dump of run 9a526ff3)."""

    def _n(self, text, rid="", desc="", bounds=(0, 0, 10, 10)):
        return {"text": text, "desc": desc, "rid": rid, "bounds": bounds}

    def test_russian_picker_by_action_id(self):
        sel = self._n("Выбрать", "com.android.documentsui:id/action_menu_select", bounds=(270, 27, 353, 74))
        ns = [self._n("Выбрано 2 объекта", "com.android.documentsui:id/action_bar_title"),
              self._n("", "com.android.documentsui:id/action_mode_close_button", "Отмена"), sel]
        self.assertIs(mf._confirm_button(ns), sel)

    def test_label_without_id_any_locale(self):
        for label in ("Select", "ВЫБРАТЬ", "открыть"):
            b = self._n(label)
            self.assertIs(mf._confirm_button([self._n("x"), b]), b)

    def test_no_confirm_on_a_plain_list(self):
        ns = [self._n("send-1-media-multi-1.jpg", "android:id/title"), self._n("", "x:id/option_menu_search", "Найти")]
        self.assertIsNone(mf._confirm_button(ns))

    def test_hidden_select_is_not_tapped(self):
        sel = self._n("Выбрать", "com.android.documentsui:id/action_menu_select", bounds=(0, 0, 0, 0))
        self.assertIsNone(mf._confirm_button([sel]))


def _testdata(name):
    here = os.path.dirname(os.path.abspath(__file__))
    with open(os.path.join(here, "testdata", name), encoding="utf-8") as f:
        return lib.parse_dump(f.read())


class GalleryConfirmRealTest(unittest.TestCase):
    """Glimpse selection mode as really dumped on 05.12 (run-eab4ac552c40): the toolbar X and the
    real confirm both carry desc "Готово"; only the `done` Button confirms."""

    class StepDev:
        """Dumps advance one per tap; the last one repeats. Taps are recorded as (rid tail, cls)."""

        def __init__(self, screens):
            self.screens, self.i, self.taps = screens, 0, []

        def nodes(self):
            return self.screens[self.i]

        def wait_for(self, pred, secs=15, step=1.5):
            return self.nodes()

        def tap_node(self, node):
            self.taps.append((node["rid"].rsplit("/", 1)[-1], node["cls"], node["text"]))
            self.i = min(self.i + 1, len(self.screens) - 1)

    def test_confirm_is_the_done_button_not_the_close_button(self):
        ns = _testdata("gallery-selected-real.xml")
        b = mf._confirm_button(ns)
        self.assertIsNotNone(b)
        self.assertEqual((b["rid"].rsplit("/", 1)[-1], b["cls"]), ("done", "Button"))

    def test_close_button_alone_is_never_a_confirm(self):
        ns = [n for n in _testdata("gallery-selected-real.xml") if not n["rid"].endswith("/done")]
        self.assertTrue(any(n["rid"].endswith("action_mode_close_button") for n in ns))
        self.assertIsNone(mf._confirm_button(ns))

    def _screens(self, last):
        albums = screen(("bc_scn_1", "", "org.lineageos.glimpse"))
        return [albums, _testdata("gallery-album-real.xml"), _testdata("gallery-selected-real.xml"), last]

    def test_pick_taps_album_thumbnail_then_done_and_returns_empty(self):
        dev = self.StepDev(self._screens(screen(("Чат", "", "im.barechat"))))
        self.assertEqual(mf.pick_in_gallery_picker(dev, "bc_scn_1", dev.nodes()), "")
        self.assertEqual([t[0] for t in dev.taps], ["", "thumbnailImageView", "done"])
        self.assertEqual(dev.taps[0][2], "bc_scn_1")
        self.assertNotIn("action_mode_close_button", [t[0] for t in dev.taps])

    def test_picker_that_stays_open_reports_did_not_close(self):
        sel = _testdata("gallery-selected-real.xml")
        dev = self.StepDev(self._screens(sel))
        why = mf.pick_in_gallery_picker(dev, "bc_scn_1", dev.nodes())
        self.assertIn("did not close", why)
        self.assertNotIn("action_mode_close_button", [t[0] for t in dev.taps])


if __name__ == "__main__":
    unittest.main()
