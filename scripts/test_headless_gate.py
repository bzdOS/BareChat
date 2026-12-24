# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Behaviour tests for scripts/headless_gate.sh: the script is run with fake
flutter/python executables that record their argv."""
import glob
import os
import subprocess
import threading

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(ROOT, "scripts", "headless_gate.sh")
N_TSV = len(glob.glob(os.path.join(ROOT, "tool", "scenario", "generated", "*.headless.g.tsv")))
N_CONSOLE = len(glob.glob(os.path.join(ROOT, "tool", "scenario", "generated", "*.console.g.tsv")))


def fake(path, code=0, out=""):
    log = str(path) + ".argv"
    with open(path, "w") as f:
        f.write('#!/bin/sh\necho "$@" >> "%s"\necho "$LD_LIBRARY_PATH" >> "%s.ld"\necho "$BC_CONSOLE_BIN" >> "%s.bcc"\n' % (log, log, log))
        if out:
            f.write("echo '%s'\n" % out)
        f.write("exit %d\n" % code)
    os.chmod(path, 0o755)
    return log


def fake_build(path, create=True, code=0, out="", profile="release"):
    """Stub core build: records its call, optionally creates the .so under $CARGO_TARGET_DIR."""
    log = str(path) + ".argv"
    with open(path, "w") as f:
        f.write('#!/bin/sh\necho "$@" >> "%s"\n' % log)
        if out:
            f.write("echo '%s'\n" % out)
        if create:
            f.write('mkdir -p "$CARGO_TARGET_DIR/%s" && : > "$CARGO_TARGET_DIR/%s/libbarechat_core.so"\n'
                    % (profile, profile))
        f.write("exit %d\n" % code)
    os.chmod(path, 0o755)
    return log


def fake_console(path):
    """A console client stub that advertises the branch's verbs and answers the
    gate's register/room/sync flow, so a console run can reach the visibility step."""
    log = str(path) + ".argv"
    with open(path, "w") as f:
        f.write('#!/bin/sh\necho "$@" >> "%s"\n' % log)
        f.write("case \"${1:-}\" in\n")
        f.write("  create-room) echo '{\"room_id\":\"!hgtest:localhost\"}' ;;\n")
        f.write("  rooms) echo '!hgtest:localhost' ;;\n")
        f.write("  \"\") echo 'usage: bc-console <register|ignore|unignore|send|rooms>' >&2; exit 2 ;;\n")
        f.write("esac\nexit 0\n")
    os.chmod(path, 0o755)
    return log


def fake_console_build(path, create=True, code=0):
    """Stub the tree's `cargo build --bin bc_console`: record its call and put a
    fake console at $CARGO_TARGET_DIR/release/bc_console."""
    log = str(path) + ".argv"
    with open(path, "w") as f:
        f.write('#!/bin/sh\necho "$@" >> "%s"\n' % log)
        if create:
            f.write('mkdir -p "$CARGO_TARGET_DIR/release"\n')
            f.write("cat > \"$CARGO_TARGET_DIR/release/bc_console\" <<'CEO'\n")
            f.write('#!/bin/sh\ncase "${1:-}" in\n')
            f.write("  create-room) echo '{\"room_id\":\"!hgtest:localhost\"}' ;;\n")
            f.write("  rooms) echo '!hgtest:localhost' ;;\n")
            f.write("  \"\") echo 'usage: bc-console <register|ignore|unignore|send|rooms>' >&2; exit 2 ;;\n")
            f.write("esac\nexit 0\n")
            f.write("CEO\nchmod +x \"$CARGO_TARGET_DIR/release/bc_console\"\n")
        f.write("exit %d\n" % code)
    os.chmod(path, 0o755)
    return log


def fake_tests_bin_build(path, create=True, code=0):
    """Stub the debug `cargo build --bin bc_console` of the core-tests leg: record
    its call and put a fake console at $CARGO_TARGET_DIR/debug/bc_console."""
    log = str(path) + ".argv"
    with open(path, "w") as f:
        f.write('#!/bin/sh\necho "$@" >> "%s"\n' % log)
        if create:
            f.write('mkdir -p "$CARGO_TARGET_DIR/debug" && '
                    'printf \'#!/bin/sh\\n\' > "$CARGO_TARGET_DIR/debug/bc_console" && '
                    'chmod +x "$CARGO_TARGET_DIR/debug/bc_console"\n')
        f.write("exit %d\n" % code)
    os.chmod(path, 0o755)
    return log


GREEN_TESTS = (
    "running 3 tests\n"
    "test alpha ... ok\n"
    "test beta ... ok\n"
    "test gamma ... ok\n"
    "test result: ok. 3 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.01s\n"
)
RED_TESTS = (
    "running 3 tests\n"
    "test alpha ... ok\n"
    "test beta ... FAILED\n"
    "test gamma ... ok\n"
    "test result: FAILED. 2 passed; 1 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.01s\n"
)


def fake_tests(path, code=0, out=GREEN_TESTS):
    """Stub the core unit-test command: record its argv and print a libtest summary."""
    log = str(path) + ".argv"
    with open(path, "w") as f:
        f.write('#!/bin/sh\necho "$@" >> "%s"\n' % log)
        for line in out.splitlines():
            f.write("echo '%s'\n" % line)
        f.write("exit %d\n" % code)
    os.chmod(path, 0o755)
    return log


def fake_tests(path, code=0, out=GREEN_TESTS, need_bin=False):
    """Stub the core unit-test command: record its argv and print a libtest summary.
    With need_bin it fails like the tests that spawn bc_console when the bin is absent."""
    log = str(path) + ".argv"
    with open(path, "w") as f:
        f.write('#!/bin/sh\necho "$@" >> "%s"\n' % log)
        if need_bin:
            f.write('[ -x "$CARGO_TARGET_DIR/debug/bc_console" ] || '
                    '{ echo "bc_console is missing"; exit 1; }\n')
        for line in out.splitlines():
            f.write("echo '%s'\n" % line)
        f.write("exit %d\n" % code)
    os.chmod(path, 0o755)
    return log


FAKE_HS = '''#!/usr/bin/env python3
import http.server, os, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.send_header("content-length", "2"); self.end_headers(); self.wfile.write(b"{}")
    def log_message(self, *a):
        pass
if sys.argv[1:] == ["--version"]:
    print("matrix-hs 9.9.9 fake")
    sys.exit(0)
s = http.server.HTTPServer(("127.0.0.1", 0), H)
open(__file__ + ".pid", "w").write(str(os.getpid()))
s.serve_forever()
'''


def fake_hs(path):
    path.write_text(FAKE_HS)
    os.chmod(path, 0o755)
    return str(path)


def run(tmp_path, args, flutter=(0, ""), python=(0, ""), env=None, build=None, console_build=None,
        core_tests=(0, GREEN_TESTS), debug_build=None):
    fl, py, bd, cb, ct = (tmp_path / "fflutter", tmp_path / "fpython", tmp_path / "fbuild",
                         tmp_path / "fconbuild", tmp_path / "ftests")
    tb = tmp_path / "ftestsbin"
    logs = {"flutter": fake(fl, *flutter), "python": fake(py, *python),
            "build": fake_build(bd, **(build or {})),
            "debug_build": fake_build(tmp_path / "fdebugbuild", profile="debug", **(debug_build or {})),
            "debug_target": str(tmp_path / "debug-target"),
            "console_build": fake_console_build(cb, **(console_build or {})),
            "tests": fake_tests(ct, *core_tests),
            "tests_bin_build": fake_tests_bin_build(tb),
            "target": str(tmp_path / "target")}
    e = {"PATH": os.environ["PATH"], "HOME": os.environ["HOME"], "HG_FLUTTER": str(fl), "HG_PYTHON": str(py),
         "HG_CORE_BUILD_CMD": str(bd), "HG_CONSOLE_BUILD_CMD": str(cb),
         "HG_CORE_DEBUG_BUILD_CMD": str(tmp_path / "fdebugbuild"),
         "HG_CORE_DEBUG_TARGET_DIR": logs["debug_target"],
         "HG_CORE_TESTS_CMD": str(ct), "HG_CORE_TESTS_BIN_CMD": str(tb),
         "HG_CORE_EXPORTS_CMD": "true",
         "HG_CORE_TARGET_DIR": logs["target"],
         "HG_TOOL_TESTS_CMD": "true",
         "HG_HS_BIN": fake_hs(tmp_path / "fhs"),
         "HG_OUT": str(tmp_path / "out"), "TMPDIR": str(tmp_path)}
    e.update(env or {})
    p = subprocess.run(["bash", SCRIPT] + args, capture_output=True, text=True, env=e)
    return p, logs


def argv(log):
    return open(log).read() if os.path.exists(log) else None


def last(p):
    return p.stdout.strip().splitlines()[-1]


def test_both_pass(tmp_path):
    p, _ = run(tmp_path, ["--core", "model"])
    assert p.returncode == 0
    assert last(p).startswith("HEADLESS GATE: OK app=ok core=model:ok scenarios=%d " % N_TSV)
    assert N_TSV > 0


def test_app_fails_core_still_runs(tmp_path):
    p, logs = run(tmp_path, ["--core", "model"], flutter=(1, "Some tests failed."))
    assert p.returncode == 1
    assert last(p).startswith("HEADLESS GATE: FAIL part=app app=fail core=model:ok")
    assert "Some tests failed." in last(p)
    assert argv(logs["python"]) is not None
    # a red app run gets the schema scenarios run once more: push_build's skip judgement
    # needs their lines even when the suite is killed or truncated
    assert app_test_argv(logs) == ["test test", "test test/barechat/schema_scenarios_test.dart"]


def test_core_fails(tmp_path):
    p, _ = run(tmp_path, ["--core", "model"], python=(1, "summary: 2 problem(s), 0 skipped"))
    assert p.returncode == 1
    assert last(p).startswith("HEADLESS GATE: FAIL part=core app=ok core=model:fail")
    assert "summary: 2 problem(s), 0 skipped" in last(p)


def test_console_missing_env_names_variable_no_leak(tmp_path):
    # self-contained console mode registers its own users: no BARECHAT_HS/WL_USER_*
    # env is required, and a supplied secret must not leak into the gate's stdout/stderr.
    binp = tmp_path / "bcc"
    fake_console(binp)
    p, _ = run(tmp_path, ["--core", "console"],
               env={"BC_CONSOLE_BIN": str(binp), "WL_USER_A": "secret-marker-xyz"})
    assert p.returncode == 0, p.stdout
    assert "core=console:ok" in last(p)
    assert "secret-marker-xyz" not in p.stdout + p.stderr


def test_driver_default_skip_and_console(tmp_path):
    p, logs = run(tmp_path, [])
    assert p.returncode == 0
    assert argv(logs["python"]) is None
    assert "core=skip:skip" in last(p)
    binp = tmp_path / "bcc"
    fake_console(binp)
    p, logs = run(tmp_path, [], env={"BC_CONSOLE_BIN": str(binp), "BARECHAT_HS": "h",
                                     "WL_USER_A": "a", "WL_USER_B": "b"})
    assert p.returncode == 0, p.stderr
    assert "--driver console" in argv(logs["python"])
    assert "core=console:ok" in last(p)


def test_console_bin_without_env_auto_skips(tmp_path):
    # the autobuild exports BC_CONSOLE_BIN unconditionally; without the HS and
    # accounts the auto-picked core must degrade to skip, not exit 2 on usage
    binp = tmp_path / "bcc"
    fake(binp)
    p, logs = run(tmp_path, [], env={"BC_CONSOLE_BIN": str(binp)})
    assert p.returncode == 0, p.stderr
    assert argv(logs["python"]) is None
    assert "core=skip:skip" in last(p)


def test_both_skip(tmp_path):
    p, logs = run(tmp_path, ["--app", "skip", "--core", "skip"])
    assert p.returncode == 0
    assert last(p).startswith("HEADLESS GATE: OK app=skip core=skip:skip ")
    assert argv(logs["flutter"]) is None and argv(logs["python"]) is None


def test_core_lib_built_and_on_ld_library_path(tmp_path):
    p, logs = run(tmp_path, ["--core", "skip"], env={"LD_LIBRARY_PATH": "/prev"})
    assert p.returncode == 0, p.stdout
    assert "app=ok" in last(p)
    assert argv(logs["build"]) is not None
    assert os.path.exists(logs["target"] + "/release/libbarechat_core.so")
    assert open(logs["flutter"] + ".ld").read().strip() == logs["target"] + "/release:/prev"


def test_cargo_target_dir_used_when_hg_core_target_dir_empty(tmp_path):
    # When HG_CORE_TARGET_DIR is empty, gate must honor CARGO_TARGET_DIR (the
    # node-shared target) instead of falling back to the in-tree target.
    external = tmp_path / "external_target"
    p, logs = run(tmp_path, ["--core", "skip"],
                  env={"HG_CORE_TARGET_DIR": "", "CARGO_TARGET_DIR": str(external), "HG_CORE_TESTS": "skip"})
    assert p.returncode == 0, p.stdout + p.stderr
    assert os.path.exists(str(external) + "/release/libbarechat_core.so")
    ld = open(logs["flutter"] + ".ld").read().strip()
    assert ld.startswith(str(external) + "/release")


def test_core_lib_build_failure_named_flutter_not_run(tmp_path):
    p, logs = run(tmp_path, ["--core", "skip"],
                  build=dict(create=False, code=101, out="error: could not compile x"))
    assert p.returncode == 1
    assert "part=app app=fail" in last(p)
    assert "core library build failed: error: could not compile x" in last(p)
    assert argv(logs["flutter"]) is None


def test_core_lib_missing_after_build(tmp_path):
    p, logs = run(tmp_path, ["--core", "skip"], build=dict(create=False))
    assert p.returncode == 1
    assert "core library missing after build: " + logs["target"] + "/release/libbarechat_core.so" in last(p)
    assert argv(logs["flutter"]) is None


def test_app_without_core_tests_still_gets_the_debug_library(tmp_path):
    p, logs = run(tmp_path, ["--core", "skip", "--core-tests", "skip"])
    assert p.returncode == 0, p.stdout
    assert os.path.exists(logs["debug_target"] + "/debug/libbarechat_core.so")


def test_debug_library_build_failure_is_named_flutter_not_run(tmp_path):
    p, logs = run(tmp_path, ["--core", "skip", "--core-tests", "skip"],
                  debug_build=dict(create=False, code=101, out="error: no debug"))
    assert p.returncode == 1
    assert "debug core library build failed: error: no debug" in last(p)
    assert argv(logs["flutter"]) is None


def test_app_skip_builds_nothing(tmp_path):
    p, logs = run(tmp_path, ["--app", "skip", "--core", "skip"])
    assert p.returncode == 0
    assert argv(logs["build"]) is None
    assert argv(logs["debug_build"]) is None


def test_console_builds_from_tree_and_runs_that_binary(tmp_path):
    # without BC_CONSOLE_BIN, --core console must build bc_console from THIS tree
    # and hand that exact path to the visibility runner — not an installed binary.
    p, logs = run(tmp_path, ["--core", "console", "--app", "skip"])
    assert p.returncode == 0, p.stdout + p.stderr
    assert "core=console:ok" in last(p)
    assert argv(logs["console_build"]) is not None
    built = logs["target"] + "/release/bc_console"
    assert os.path.exists(built)
    # one runner call per console scenario: every call must get the tree's binary
    bcc = [l for l in open(logs["python"] + ".bcc").read().splitlines() if l]
    assert bcc and set(bcc) == {built}


def test_console_scenarios_get_their_own_user_pairs(tmp_path):
    # one pair per scenario (plus the smoke pair), all distinct: a shared pair
    # would put every scenario's room into one room list and break the checks.
    binp = tmp_path / "bcc"
    clog = fake_console(binp)
    p, _ = run(tmp_path, ["--core", "console", "--app", "skip"], env={"BC_CONSOLE_BIN": str(binp)})
    assert p.returncode == 0, p.stdout + p.stderr
    assert "core=console:ok" in last(p)
    regs = [l.split()[1] for l in open(clog).read().splitlines() if l.startswith("register ")]
    assert len(regs) == 2 * (N_CONSOLE + 1)
    assert len(regs) == len(set(regs))


def test_console_red_scenario_names_file_and_summary(tmp_path):
    binp = tmp_path / "bcc"
    fake_console(binp)
    p, _ = run(tmp_path, ["--core", "console", "--app", "skip"],
               python=(1, "summary: 1 problem(s), 0 skipped"), env={"BC_CONSOLE_BIN": str(binp)})
    assert p.returncode == 1
    assert "core=console:fail" in last(p)
    names = [os.path.basename(f) for f in glob.glob(
        os.path.join(ROOT, "tool", "scenario", "generated", "*.console.g.tsv"))]
    assert any(n in last(p) for n in names)
    assert "summary: 1 problem(s), 0 skipped" in last(p)


def test_console_jobs_one_runs_every_scenario(tmp_path):
    binp = tmp_path / "bcc"
    fake_console(binp)
    p, logs = run(tmp_path, ["--core", "console", "--app", "skip"],
                  env={"BC_CONSOLE_BIN": str(binp), "HG_CONSOLE_JOBS": "1"})
    assert p.returncode == 0, p.stdout + p.stderr
    runs = [l for l in argv(logs["python"]).splitlines() if "--driver console" in l]
    assert len(runs) == N_CONSOLE


def test_console_stale_binary_refused_loudly(tmp_path):
    stale = tmp_path / "stale-bc"
    fake(stale)  # no usage verbs: the installed-trunk case
    p, _ = run(tmp_path, ["--core", "console", "--app", "skip"],
               env={"BC_CONSOLE_BIN": str(stale)})
    assert p.returncode == 1
    assert "lacks ignore/unignore verbs" in last(p)
    assert str(stale) in last(p)


def test_core_tests_green_counted_in_line(tmp_path):
    p, logs = run(tmp_path, ["--app", "skip", "--core", "skip"])
    assert p.returncode == 0, p.stdout + p.stderr
    assert "core_tests=3" in last(p)
    assert "--test-threads=1" in argv(logs["tests"])


def test_core_tests_provide_console_bin(tmp_path):
    # `cargo test --lib` builds no bin and sets no CARGO_BIN_EXE_bc_console: the
    # core-tests leg must build bc_console itself (debug, beside the test binary)
    # even when --core console does not run at all.
    p, logs = run(tmp_path, ["--app", "skip", "--core", "skip"], core_tests=(0, GREEN_TESTS, True))
    assert p.returncode == 0, p.stdout + p.stderr
    assert "core_tests=3" in last(p)
    assert argv(logs["tests_bin_build"]) is not None
    assert os.path.exists(logs["target"] + "/debug/bc_console")


def test_core_tests_red_paints_line_with_first_failed(tmp_path):
    p, _ = run(tmp_path, ["--app", "skip", "--core", "skip"], core_tests=(1, RED_TESTS))
    assert p.returncode == 1
    assert "HEADLESS GATE: FAIL part=core-tests" in last(p)
    assert "core test failed: beta" in last(p)


def test_core_tests_red_when_an_export_ends_on_a_null_handle(tmp_path):
    check = tmp_path / "exports"
    check.write_text("#!/bin/sh\necho 'check_ffi_null_handle: 2 called, 1 offending'\nexit 1\n")
    os.chmod(check, 0o755)
    p, _ = run(tmp_path, ["--app", "skip", "--core", "skip"], env={"HG_CORE_EXPORTS_CMD": str(check)})
    assert p.returncode == 1
    assert "HEADLESS GATE: FAIL part=core-tests" in last(p)
    assert "1 offending" in last(p)


def test_core_tests_timeout_is_named_not_a_hang(tmp_path):
    # a suite that runs past HG_CORE_TESTS_TIMEOUT is reported as a timeout of the
    # core-tests part, so the red line names the leg instead of the harness's step=-
    slow = tmp_path / "slowtests"
    slow.write_text("#!/bin/sh\nsleep 5\n")
    os.chmod(slow, 0o755)
    p, _ = run(tmp_path, ["--app", "skip", "--core", "skip"],
               env={"HG_CORE_TESTS_CMD": str(slow), "HG_CORE_TESTS_TIMEOUT": "1"})
    assert p.returncode == 1
    assert "HEADLESS GATE: FAIL part=core-tests" in last(p)
    assert "core tests timed out after 1s" in last(p)


def test_core_tests_switch_skips_step(tmp_path):
    p, logs = run(tmp_path, ["--app", "skip", "--core", "skip", "--core-tests", "skip"])
    assert p.returncode == 0
    assert "core_tests=skip" in last(p)
    assert argv(logs["tests"]) is None


def test_core_tests_env_switch_skips_step(tmp_path):
    p, logs = run(tmp_path, ["--app", "skip", "--core", "skip"], env={"HG_CORE_TESTS": "skip"})
    assert p.returncode == 0
    assert "core_tests=skip" in last(p)
    assert argv(logs["tests"]) is None


def test_core_tests_bad_switch_is_usage_error(tmp_path):
    p, logs = run(tmp_path, ["--core-tests", "maybe"])
    assert p.returncode == 2
    assert argv(logs["tests"]) is None


def app_test_argv(logs):
    """The `flutter test` calls without the JSON report argument. Only the first call,
    the suite itself, writes the per-test report app.json beside app.log."""
    report = " --file-reporter json:" + os.path.join(os.path.dirname(logs["target"]), "out", "app.json")
    calls = [l for l in argv(logs["flutter"]).splitlines() if l.startswith("test")]
    assert [c.endswith(report) for c in calls] == [True] + [False] * (len(calls) - 1)
    return [c.removesuffix(report) for c in calls]


def test_app_runs_whole_suite_by_default(tmp_path):
    p, logs = run(tmp_path, ["--core", "skip"])
    assert p.returncode == 0
    assert app_test_argv(logs) == ["test test"]


def test_app_tests_env_narrows_to_existing_files(tmp_path):
    p, logs = run(tmp_path, ["--core", "skip"],
                  env={"HG_APP_TESTS": "test/barechat/schema_scenarios_test.dart test/none/gone_test.dart"})
    assert p.returncode == 0
    assert app_test_argv(logs) == ["test test/barechat/schema_scenarios_test.dart"]


def test_app_tests_env_with_no_existing_file_runs_schema_test(tmp_path):
    p, logs = run(tmp_path, ["--core", "skip"], env={"HG_APP_TESTS": "test/none/gone_test.dart"})
    assert p.returncode == 0
    assert app_test_argv(logs) == ["test test/barechat/schema_scenarios_test.dart"]


def test_parallel_console_gates_each_get_their_own_server(tmp_path):
    # no port is chosen by the gate: the system gives each server its own, so two
    # gates at once cannot meet on one and answer each other's readiness probe.
    binp = tmp_path / "bcc"
    fake_console(binp)
    urls = tmp_path / "urls"
    wrap = tmp_path / "bcc-url"
    wrap.write_text("#!/bin/sh\necho \"$BARECHAT_HS\" >> '%s'\nexec '%s' \"$@\"\n" % (urls, binp))
    os.chmod(wrap, 0o755)
    got = {}

    def gate(name):
        td = tmp_path / name
        td.mkdir()
        got[name], _ = run(td, ["--core", "console", "--app", "skip"], env={"BC_CONSOLE_BIN": str(wrap)})

    threads = [threading.Thread(target=gate, args=(n,)) for n in ("gate0", "gate1")]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    for p in got.values():
        assert p.returncode == 0, p.stdout + p.stderr
    assert len({u for u in urls.read_text().split() if u}) == 2


def test_console_reason_names_the_failed_step_and_what_it_expected(tmp_path):
    # "2 problem(s)" alone sends the reader to a log: the reason carries the first
    # failed step and its detail.
    lines = (ROOT + "/scripts/headless_gate.sh")
    text = open(lines, encoding="utf-8").read()
    fn = text[text.index("first_problem() {"):]
    fn = fn[:fn.index("\n}\n") + 3]
    log = tmp_path / "s.log"
    log.write_text("s.tsv\topen\tpass\t\ns.tsv\ttap-send\tfail\texpected a sent event\n"
                   "s.tsv\tshown\tfail\tfollows\nsummary: 2 problem(s), 0 skipped\n")
    p = subprocess.run(["bash", "-c", fn + 'first_problem "$1"', "x", str(log)],
                       capture_output=True, text=True)
    assert p.stdout == "step tap-send: expected a sent event", p.stdout + p.stderr


def test_verdict_names_the_tree_it_judged(tmp_path):
    # a verdict without its commit is read as the tip's (22.12: a 16-commit-old
    # HEADLESS FAIL was taken for the trunk tip's); the row must carry the sha
    p, _ = run(tmp_path, ["--app", "skip", "--core", "skip", "--core-tests", "skip"])
    assert p.returncode == 0
    line = last(p)
    g = subprocess.run(["git", "-C", ROOT, "rev-parse", "--short=12", "HEAD"],
                       capture_output=True, text=True)
    if g.returncode != 0:
        assert " sha=unknown " in line, line
        return
    sha = g.stdout.strip()
    assert (" sha=%s " % sha) in line or (" sha=%s+dirty " % sha) in line, line


def test_red_tool_test_fails_the_gate(tmp_path):
    cmd = tmp_path / "ftool"
    fake(cmd, 1, "FAIL: test_send_message_passes_on_model (x)")
    p, _ = run(tmp_path, ["--core", "model"], env={"HG_TOOL_TESTS_CMD": str(cmd)})
    assert p.returncode == 1
    assert "HEADLESS GATE: FAIL part=tool-tests app=ok" in last(p)
    assert "test_send_message_passes_on_model" in last(p)


def test_gate_runs_the_runner_tests_by_default(tmp_path):
    p, logs = run(tmp_path, ["--core", "skip", "--app", "run"], env={"HG_TOOL_TESTS_CMD": ""})
    assert p.returncode == 0
    assert "test/tool/test_headless_runner.py" in argv(logs["python"])


def wire_env_flutter(tmp_path):
    """A flutter stub that records what it was told about the homeserver."""
    path = tmp_path / "wireflutter"
    seen = tmp_path / "wire.env"
    path.write_text("#!/bin/sh\necho \"$BC_WIRE_REQUIRED $BC_WIRE_HS $E2E_HS $BC_WIRE_HS_VERSION\" >> '%s'\n" % seen)
    os.chmod(path, 0o755)
    return str(path), seen


def test_app_part_gives_the_wire_tests_a_server_of_its_own_and_ends_it(tmp_path):
    flutter, seen = wire_env_flutter(tmp_path)
    p, _ = run(tmp_path, ["--core", "skip"], env={"HG_FLUTTER": flutter})
    assert p.returncode == 0, p.stdout + p.stderr
    required, url, e2e, version = seen.read_text().split()
    assert version == "9.9.9"
    assert required == "1" and url == e2e and url.startswith("http://127.0.0.1:")
    pid = int((tmp_path / "fhs.pid").read_text())
    assert not os.path.exists("/proc/%d" % pid), "the server outlived the gate"
    assert not glob.glob(str(tmp_path / "headless-gate-hs-*")), "its data dir stayed"


def test_no_homeserver_is_red_not_a_skip(tmp_path):
    p, logs = run(tmp_path, ["--core", "skip"], env={"HG_HS_BIN": str(tmp_path / "absent")})
    assert p.returncode == 1
    assert "the wire tests have no homeserver" in last(p)
    assert argv(logs["flutter"]) is None


def test_narrowed_app_tests_without_a_wire_test_need_no_server(tmp_path):
    p, _ = run(tmp_path, ["--core", "skip"],
               env={"HG_HS_BIN": str(tmp_path / "absent"),
                    "HG_APP_TESTS": "test/barechat/schema_scenarios_test.dart"})
    assert p.returncode == 0, p.stdout
