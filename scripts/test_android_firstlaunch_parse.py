# START_TEST_ANDROID_FIRSTLAUNCH_PARSE
# purpose: check the first-launch loop's offline verdicts against fixture logcat and store text.
# intent: fail if errscreen, plaintext or summary parsing is reverted.
# input: none. output: unittest result. sideEffects: temp files only.
# END_TEST_ANDROID_FIRSTLAUNCH_PARSE
import os, subprocess, tempfile, unittest

LIB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "android_firstlaunch_parse.sh")


def run(fn, *args, text=None):
    with tempfile.TemporaryDirectory() as d:
        a = list(args)
        if text is not None:
            p = os.path.join(d, "f")
            open(p, "w").write(text)
            a = [p]
        out = subprocess.run(["sh", "-c", '. "$0"; "$@"', LIB, fn, *a],
                             capture_output=True, text=True, check=True).stdout
        return out.strip()


class Parse(unittest.TestCase):
    def test_errscreen(self):
        self.assertEqual(run("fl_errscreen", text="I BAREMAIN 8 ok\n"), "0")
        self.assertEqual(run("fl_errscreen", text="I other\n"), "1")
        self.assertEqual(run("fl_errscreen", text="BAREMAIN 8\nStoreKeyUnavailable\n"), "1")

    def test_plaintext(self):
        self.assertEqual(run("fl_plaintext", text='{"store-cipher-key-v1":"x"}'), "0")
        self.assertEqual(run("fl_plaintext", text='{"a":1}'), "1")
        self.assertEqual(run("fl_plaintext", text=""), "1")

    def test_summary(self):
        self.assertEqual(run("fl_summary", "1", "5", "2", "3", "6", "4"),
                         "crashes=1/5 errscreen=2 plaintext=3 unmeasured=6 unencrypted=4")

    def test_store_state_not_debuggable(self):
        self.assertEqual(run("fl_store_state", text="run-as: package not debuggable: im.barechat\n"), "unmeasured")
        self.assertEqual(run("fl_store_state", text="run-as: unknown package: im.barechat\n"), "unmeasured")
        self.assertEqual(run("fl_store_state", text='{"store-cipher-key-v1":"x"}'), "ok")
        self.assertEqual(run("fl_store_state", text='{"a":1}'), "ok")

    def test_exit_codes(self):
        c = lambda *a: run("fl_exit_code", *a)
        self.assertEqual(c("0", "0", "0", "0"), "0")
        self.assertEqual(c("0", "0", "0", "2"), "3")
        self.assertEqual(c("1", "0", "0", "2"), "1")
        self.assertEqual(c("0", "1", "0", "0"), "1")
        self.assertEqual(c("0", "0", "1", "0"), "1")


if __name__ == "__main__":
    unittest.main()
