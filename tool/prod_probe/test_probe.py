import json, os, stat, sys, tempfile, unittest
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import probe

TH = dict(probe.DEFAULT_THRESHOLDS)
SECRET = "tok-SECRET-123"


def fake_console(d, behaviour):
    """A fake bc_console in a temp dir; logs argv to argv.log."""
    p = os.path.join(d, "bc_console")
    with open(p, "w") as f:
        f.write("#!/usr/bin/env python3\nimport sys,json,os\n"
                "open(os.path.join(os.path.dirname(__file__),'argv.log'),'a').write(json.dumps(sys.argv)+'\\n')\n"
                "v=sys.argv[1]\n" + behaviour)
    os.chmod(p, 0o755)
    return p


GOOD = '''
if v=="first-sync": print(json.dumps({"step":"first_sync","ok":True,"ms":5,"detail":{"login_ms":5,"first_sync_ms":9,"rooms_usable_ms":10,"rooms":3,"room_ids":["!a:x","!b:x","!p:x"]}}))
elif v=="open-room": print(json.dumps({"step":"open_rooms","ok":True,"ms":5,"detail":{"ok":True,"rooms":[{"room_id":"!a:x","ok":True,"ms":10,"timeline_ms":4}]}}))
elif v=="roundtrip": print(json.dumps({"step":"roundtrip","ok":True,"ms":5,"detail":{"sent_ms":1,"received_ms":2}}))
'''
BAD_SYNC = GOOD.replace('"step":"first_sync","ok":True', '"step":"first_sync","ok":False', 1).replace('"login_ms":5', '"error":"boom"', 1)


class T(unittest.TestCase):
    def env(self, d, console):
        tok = os.path.join(d, "token")
        open(tok, "w").write(SECRET)
        return {"BARECHAT_HS": "http://hs.invalid", "BC_TOKEN_FILE": tok, "PROBE_ROOM_ID": "!p:x",
                "PROBE_HUB_ASSIGNEE": "head", "PROBE_HUB_PROJECT": "proj", "PROBE_HUB_BY": "probe",
                "PROBE_CONSOLE": console, "PROBE_OUT_DIR": os.path.join(d, "out"),
                "PROBE_THRESHOLDS": os.path.join(d, "none.json"), "PATH": os.environ["PATH"],
                "PROBE_UNDER_TEST": "1", "HUBD_TEAM_DIR": tempfile.mkdtemp()}

    def test_thresholds(self):
        ok = {"ok": True, "detail": {"login_ms": 1, "first_sync_ms": 31000, "rooms_usable_ms": 1}}
        self.assertEqual(probe.check_thresholds("first_sync", ok, TH)[0][0], "first_sync")
        ok["detail"]["first_sync_ms"] = 30000
        self.assertEqual(probe.check_thresholds("first_sync", ok, TH), [])
        rooms = {"ok": True, "detail": {"rooms": [{"ok": True, "ms": 5001}, {"ok": True, "ms": 10}]}}
        self.assertEqual(len(probe.check_thresholds("open_rooms", rooms, TH)), 1)
        self.assertEqual(len(probe.check_thresholds("x", {"ok": False, "detail": {"error": "e"}}, TH)), 1)

    def test_threshold_file_overrides(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "t.json"); json.dump({"login_ms": 7}, open(p, "w"))
            t = probe.load_thresholds(p)
            self.assertEqual(t["login_ms"], 7); self.assertEqual(t["first_sync_ms"], 30000)

    def test_green_run_jsonl_no_task_no_secret_in_argv(self):
        with tempfile.TemporaryDirectory() as d:
            c = fake_console(d, GOOD)
            self.assertEqual(probe.main(self.env(d, c)), 0)
            lines = open(os.path.join(d, "out", "probe.jsonl")).read().splitlines()
            self.assertEqual(len(lines), 1)
            rec = json.loads(lines[0])
            self.assertTrue(rec["ok"]); self.assertEqual([s["step"] for s in rec["steps"]], ["first_sync", "open_rooms", "roundtrip"])
            self.assertNotIn("room_ids", json.dumps(rec))
            argv = open(os.path.join(d, "argv.log")).read()
            self.assertNotIn(SECRET, argv)
            self.assertNotIn("revoke-check", argv)
            self.assertFalse(os.path.exists(os.path.join(d, "out", "state.json")))

    def test_argv_construction(self):
        cmd = probe.build_cmd("/x/bc", "open-room", [30, "!a:x"])
        self.assertEqual(cmd, ["/x/bc", "open-room", "30", "!a:x"])
        self.assertFalse(any("pass" in a or SECRET in a for a in cmd))

    def test_failing_step_files_exactly_one_task_and_dedupes(self):
        calls = []
        def runner(cmd, **kw):
            calls.append(cmd)
            class R: stdout = "created task 42\n"
            return R
        with tempfile.TemporaryDirectory() as d:
            sp = os.path.join(d, "state.json")
            env = self.env(d, "x")
            probe.file_failures([("first_sync", "boom")], sp, env, 1000, runner)
            self.assertEqual(len(calls), 1); self.assertEqual(calls[0][:3], ["hub", "task", "add"])
            self.assertIn("head", calls[0]); self.assertIn("proj", calls[0])
            probe.file_failures([("first_sync", "boom2")], sp, env, 1000 + 600, runner)
            self.assertEqual(len(calls), 2); self.assertEqual(calls[1][:4], ["hub", "task", "update", "42"])
            probe.file_failures([("open_rooms", "x")], sp, env, 1000 + 700, runner)
            self.assertEqual(calls[2][:3], ["hub", "task", "add"])
            probe.file_failures([("first_sync", "late")], sp, env, 1000 + 600 + 4000, runner)
            self.assertEqual(calls[3][:3], ["hub", "task", "add"])

    def test_main_failure_records_and_state(self):
        with tempfile.TemporaryDirectory() as d:
            c = fake_console(d, BAD_SYNC)
            env = self.env(d, c)
            fakehub = os.path.join(d, "bin"); os.makedirs(fakehub)
            h = os.path.join(fakehub, "hub")
            open(h, "w").write("#!/bin/sh\necho \"$@\" >> %s/hub.log\necho 7\n" % d); os.chmod(h, 0o755)
            env["PATH"] = fakehub + os.pathsep + env["PATH"]
            self.assertEqual(probe.main(env), 1)
            self.assertEqual(len(open(os.path.join(d, "hub.log")).read().splitlines()), 1)
            self.assertEqual(json.load(open(os.path.join(d, "out", "state.json")))["first_sync"]["task_id"], "7")
            self.assertFalse(json.loads(open(os.path.join(d, "out", "probe.jsonl")).read())["ok"])

    def test_guard_refuses_live_and_inherited_hub_dir(self):
        for bad in ("", "/var/not-a-temp-dir", "/etc"):
            with self.assertRaises(RuntimeError):
                probe.guard_hub_dir({"PROBE_UNDER_TEST": "1", "HUBD_TEAM_DIR": bad})
        with self.assertRaises(RuntimeError):
            probe.guard_hub_dir({"PROBE_UNDER_TEST": "1"})
        probe.guard_hub_dir({"PROBE_UNDER_TEST": "1", "HUBD_TEAM_DIR": tempfile.mkdtemp()})
        calls = []
        with self.assertRaises(RuntimeError):
            probe.file_failures([("s", "r")], "/nonexistent/state.json",
                                {"PROBE_UNDER_TEST": "1", "HUBD_TEAM_DIR": "/var/not-a-temp-dir"}, 1, lambda *a, **k: calls.append(a))
        self.assertEqual(calls, [])

    def test_missing_env(self):
        self.assertEqual(probe.main({"PATH": "/x"}), 2)


if __name__ == "__main__":
    unittest.main()
