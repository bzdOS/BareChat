# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_MEDIA_ANDROID_FIXES
# purpose: One behaviour test per media step that was red in autobuild verdict d3bfce4a: the evidence
#   shape the real run produced (peer fetchmedia JSON without "path", a failed last dump, gal's
#   Pictures/BareChat album for videos, the share page's refusal text, a saved-file step that starts
#   outside the room).
# END_TEST_MEDIA_ANDROID_FIXES

import json
import os
import shutil
import sys
import tempfile
import unittest
import unittest.mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import media_fixtures as mf  # noqa: E402
import scenario_lib as lib  # noqa: E402
import test_media_steps as T  # noqa: E402


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        for p in (T.NEW, unittest.mock.patch.object(mf.time, "sleep", lambda s: None)):
            p.start()
            self.addCleanup(p.stop)


class ExifPeerJson(Base):
    def test_exif_checked_from_the_file_the_peer_saved_not_a_path_key(self):
        fx = {}
        orig = mf.make_fixture

        def spy(k, outdir, name=None):
            f = orig(k, outdir, name)
            fx[f["name"]] = f
            return f

        def peer(*a):
            if a[0] != "fetchmedia":
                return True, "{}"
            n = a[2][5:]
            os.makedirs(os.path.join(self.tmp.name, "media-fetched"), exist_ok=True)
            shutil.copy(fx[n]["path"], os.path.join(self.tmp.name, "media-fetched", n))
            # exactly the keys peer.py printed in run 725726 (no "path")
            return True, json.dumps({"event_id": "$e", "has_thumbnail": False, "msgtype": "m.image", "name": n,
                                     "ok": True, "sha256": fx[n]["sha256"], "size": 1, "video_note": False,
                                     "voice": False})
        r = T.FakeRunner(T.FakeDev(self.tmp.name, [T.dump("Share to...", "RoomX")]), peer)
        with unittest.mock.patch.object(mf, "make_fixture", spy):
            ok, _, note = mf.step_send(r, "image_exif")
        self.assertTrue(ok, note)


class StagedBlindDump(Base):
    def test_failed_last_dump_is_reread_not_reported_as_missing_files(self):
        class Dev(T.PickerDev):
            blind = 0

            def nodes(s):
                if s.state == "staged" and s.blind < 3:  # wait_for's three polls all fail to dump
                    s.blind += 1
                    return []
                return T.PickerDev.nodes(s)
        dev = Dev(self.tmp.name)
        why, _ = mf.pick_and_send_via_app(dev, [dev.N1, dev.N2])
        self.assertIsNone(why)

    def test_still_unreadable_says_unreadable(self):
        class Dev(T.PickerDev):
            def nodes(s):
                return [] if s.state == "staged" else T.PickerDev.nodes(s)
        dev = Dev(self.tmp.name)
        why, label = mf.pick_and_send_via_app(dev, [dev.N1, dev.N2])
        self.assertIn("unreadable", why)
        self.assertEqual(label, "no-staged")


class AutosaveVideoAlbum(T.Autosave):
    def test_video_is_looked_for_in_pictures_barechat(self):
        def album(fixes, after):
            d = "/sdcard/Pictures/BareChat"  # literal: where gal puts image and video with album BareChat
            names = ["1_" + f["name"] for f in fixes.values()]
            sha = {d + "/1_" + f["name"]: f["sha256"] for f in fixes.values()}
            return {"list": {d: names}, "sha": sha, "after": sha}
        (ok, _, note), _ = self.run_autosave(album)
        self.assertTrue(ok, note)

    def test_video_only_in_movies_is_not_accepted(self):
        def album(fixes, after):
            lst = {"/sdcard/Pictures/BareChat": ["1_" + fixes["image"]["name"]],
                   "/sdcard/Movies/BareChat": ["1_" + fixes["video"]["name"]]}
            sha = {"/sdcard/Pictures/BareChat/1_" + fixes["image"]["name"]: fixes["image"]["sha256"]}
            return {"list": lst, "sha": sha, "after": sha}
        (ok, _, note), _ = self.run_autosave(album)
        self.assertFalse(ok)
        self.assertIn("not in album", note)


class ShareRefused(Base):
    FX = {"name": "offline-1-media-test.pdf", "path": "/x", "mime": "application/pdf", "kind": "file"}

    def test_share_page_error_is_reported_and_picker_left(self):
        picker = T.dump("Share to...", "RoomX")
        refused = T.dump("Share to...", "offline-1-media-test.pdf",
                         "Failed to share: Exception: UploadMediaForRoom failed: error sending request", "RoomX")
        dev = T.FakeDev(self.tmp.name, [picker, picker, refused])
        seen = []
        with unittest.mock.patch.object(mf.lib, "ensure_chat_list", lambda d, sleep=None, **k: seen.append(1) or ""):
            why = mf._share_into_room(T.FakeRunner(dev), self.FX, "enc")
        self.assertIn("stayed on the share page", why)
        self.assertIn("UploadMediaForRoom failed", why)
        self.assertEqual(seen, [1])


class SavedStepStartsInRoom(Base):
    def test_room_opened_before_bubble_is_looked_for(self):
        t = T.SavedSha("test_ok")
        t.tmp = self.tmp
        (ok, _, note), dev, r = t.run_saved(device_sha=lambda fx: fx["sha256"])
        self.assertTrue(ok, note)
        self.assertEqual(r.opened, ["RoomX"])


if __name__ == "__main__":
    unittest.main()
