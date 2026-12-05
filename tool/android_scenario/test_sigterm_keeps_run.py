"""Behaviour: SIGTERM during the steps keeps the run dir (exit 124, steps.tsv, SCENARIO line)."""
import glob
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))

CHILD = r'''
import os, sys, time
sys.path.insert(0, %(here)r)
import scenario as sc

class Dev:
    def __init__(self, *a, **k):
        self.mode = ""
    def adb(self, *a, **k):
        return "installerPackageName=x" if "dumpsys" in a else ""
sc.Device = Dev
sc.install = lambda dev: "abc123"
sc.prepare_accounts = lambda rid, env: (3, [])
sc.need = lambda n: os.environ.setdefault(n, "x")
sc.lib.mode_from_package_dump = lambda txt: "release"
sc.lib.stand_reach = None

class R:
    def __init__(self, dev, env):
        self.rows, self.notes, self.latency, self.row_ms = [], [], [], []
        self._step_t0 = None
    def record(self, name, ok, files, note=""):
        self.rows.append((name, ok, files, note)); self.row_ms.append(0)
        print("%%s %%s" %% (name, ok), flush=True)
    def run(self):
        self.record("first_step", True, [], "")
        open(os.path.join(os.environ["SCENARIO_OUT_DIR"], "READY"), "w").close()
        time.sleep(60)
    def peer_logout(self):
        print("PEER_LOGOUT_CALLED", flush=True)
sc.Runner = R
sc.lib.provenance_verdict = lambda e, s: (True, "ok")
sys.argv = ["scenario.py"]
sys.exit(sc.run_locked(sc.lib.out_parent(os.environ)))
'''


def test_sigterm_keeps_run_dir():
    base = tempfile.mkdtemp()
    out = os.path.join(base, "out")
    os.makedirs(out)
    env = dict(os.environ, SCENARIO_OUT_DIR=out, PYTHONDONTWRITEBYTECODE="1",
               STAND_HOMESERVER="h", STAND_ACCOUNTS_FILE=os.path.join(base, "acc"),
               BC_CONSOLE_BIN="c", ANDROID_SERIAL="s", SCENARIO_MODE="release",
               SCENARIO_PHONE="p", SCENARIO_PEER="q", SCENARIO_THIRD="t")
    try:
        p = subprocess.Popen([sys.executable, "-c", CHILD % {"here": HERE}], env=env,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        ready = os.path.join(out, "READY")
        deadline = time.time() + 30
        while not os.path.exists(ready) and time.time() < deadline and p.poll() is None:
            time.sleep(0.05)
        assert os.path.exists(ready), "child never reached the step: " + p.communicate()[1]
        p.send_signal(signal.SIGTERM)
        so, se = p.communicate(timeout=30)
        assert p.returncode == 124, (p.returncode, so, se)
        runs = glob.glob(os.path.join(out, "run-release-*"))
        assert len(runs) == 1, (os.listdir(out), se)
        assert not glob.glob(os.path.join(out, ".work-*"))
        tsv = open(os.path.join(runs[0], "steps.tsv")).read().splitlines()
        rows = [l.split("\t") for l in tsv[2:]]
        assert ["first_step", "OK"] in [r[:2] for r in rows], tsv
        assert rows[-1][0] == "scenario_killed" and rows[-1][1] == "FAIL", tsv
        assert "SIGTERM" in rows[-1][4], tsv
        assert any(l.startswith("SCENARIO: FAIL") and "scenario_killed" in l for l in so.splitlines()), so
        assert "PEER_LOGOUT_CALLED" in so, so
    finally:
        shutil.rmtree(base, ignore_errors=True)
