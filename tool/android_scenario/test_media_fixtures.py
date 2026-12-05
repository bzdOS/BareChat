# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_MEDIA_FIXTURES
# purpose: Offline tests of the media fixtures (built for real in a temp dir) and the EXIF parser.
# END_TEST_MEDIA_FIXTURES

import os
import sys
import tempfile
import unittest
import unittest.mock
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import media_fixtures as mf  # noqa: E402


class Fixtures(unittest.TestCase):
    def test_all_kinds_built_small_with_sha(self):
        with tempfile.TemporaryDirectory() as d:
            for k in mf.KINDS:
                fx = mf.make_fixture(k, d)
                self.assertTrue(0 < os.path.getsize(fx["path"]) < 5 * 1024 * 1024, k)
                self.assertEqual(fx["sha256"], mf.sha256_file(fx["path"]))
            self.assertTrue(mf.make_fixture("nonlatin", d)["name"] == "отчёт-тест.pdf")
            self.assertTrue(zipfile.is_zipfile(mf.make_fixture("archive", d)["path"]))
            self.assertTrue(open(mf.make_fixture("file", d)["path"], "rb").read().startswith(b"%PDF"))

    def test_exif_parser_both_directions(self):
        with tempfile.TemporaryDirectory() as d:
            exif = open(mf.make_fixture("image_exif", d)["path"], "rb").read()
            plain = open(mf.make_fixture("image", d)["path"], "rb").read()
        self.assertEqual(mf.jpeg_make(exif), mf.EXIF_MAKE)
        self.assertIsNone(mf.jpeg_make(plain))
        self.assertNotEqual(mf.jpeg_make(exif.replace(b"BareChatCam", b"OtherCamera")), mf.EXIF_MAKE)

    def test_video_note_square(self):
        with tempfile.TemporaryDirectory() as d:
            p = mf.make_fixture("video_note", d)["path"]
            import subprocess
            out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=width,height",
                                  "-of", "csv=p=0", p], capture_output=True, text=True).stdout.split()
            self.assertEqual(out[0], "320,320")

    def test_large_exact_size_stable_sha_chunked(self):
        import time
        with tempfile.TemporaryDirectory() as d:
            t0 = time.time()
            fx = mf.make_fixture("file_large", d)
            self.assertEqual(os.path.getsize(fx["path"]), 104857601)
            self.assertEqual(mf.LARGE_SIZE, 104857601)
            self.assertEqual(mf.write_large(os.path.join(d, "again.bin")), fx["sha256"])
            self.assertLess(time.time() - t0, 30)

    def test_large_writer_small_size_chunks_and_content_depends_on_chunk_size_only_by_data(self):
        with tempfile.TemporaryDirectory() as d:
            sizes = []
            real_open = open

            class Spy:
                def __init__(s, f):
                    s.f = f

                def write(s, b):
                    sizes.append(len(b))
                    return s.f.write(b)

                def __enter__(s):
                    return s

                def __exit__(s, *a):
                    s.f.close()
            p = os.path.join(d, "x.bin")
            with unittest.mock.patch("builtins.open", lambda path, mode="r", *a: Spy(real_open(path, mode))
                                     if path == p else real_open(path, mode, *a)):
                sha = mf.write_large(p, size=2500, chunk=1000)
            self.assertEqual(sizes, [1000, 1000, 500])
            self.assertEqual(os.path.getsize(p), 2500)
            self.assertEqual(sha, mf.sha256_file(p))
            self.assertEqual(mf.write_large(os.path.join(d, "y.bin"), 2500, 1000), sha)
            self.assertNotEqual(mf.write_large(os.path.join(d, "z.bin"), 2501, 1000), sha)

    def test_scan_volume_is_one_media_store_call(self):
        calls = []
        dev = unittest.mock.Mock(adb=lambda *a: calls.append(a) or "")
        mf.media_scan(dev)
        self.assertEqual(calls, [("shell", "content", "call", "--uri", "content://media",
                                  "--method", "scan_volume", "--arg", "external_primary")])

    def test_fetch_is_one_call_with_wait_and_process_timeout(self):
        seen = []

        class R:
            dev = unittest.mock.Mock(outdir="/o")

            def peer_full(self, *a, **kw):
                seen.append((a, kw))
                return False, '{"ok": false, "error": "not_found"}'
        j = mf._fetch(R(), "enc", {"name": "x.bin"}, 300)
        self.assertEqual(j["error"], "not_found")
        self.assertEqual(len(seen), 1)
        self.assertEqual(seen[0][0], ("fetchmedia", "enc", "name:x.bin", "/o/media-fetched", "300"))
        self.assertGreaterEqual(seen[0][1]["timeout"], 300 + 300)


if __name__ == "__main__":
    unittest.main()
