import json, os, subprocess, sys
import pytest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "verdict_task.py")
SHA1 = "aaaaaaaaaaaa1111111111111111111111111111"
SHA2 = "bbbbbbbbbbbb2222222222222222222222222222"
L_MEDIA = "LINUX FAIL step=run GATE=1 REPEAT=20 SCENARIO=FAIL step=media_send_images_multi table=x"
L_WIN = "WINDOWS FAIL step=agent_no_network prune=FAIL scenario=FAIL SCENARIO: FAIL step=agent_no_network run killed"
L_AND = "ANDROID FAIL step=delete_message_both_sides rc=1"


@pytest.fixture
def env(tmp_path):
    hub = tmp_path / "hub"
    hub.write_text('#!/usr/bin/env python3\nimport sys,os\n'
                   'open(os.environ["FAKE_ARGV"],"a").write(repr(sys.argv[1:])+"\\n")\n'
                   'if sys.argv[1:3]==["task","list"]:\n'
                   '    sys.stdout.write(open(os.environ["FAKE_TASKS"]).read())\n')
    hub.chmod(0o755)
    e = dict(os.environ, VERDICT_TASK_HUB=str(hub), VERDICT_TASK_LOG=str(tmp_path / "vt.log"),
             VERDICT_TASK_GIT_DIRS=str(tmp_path / "nogit"), FAKE_ARGV=str(tmp_path / "argv"),
             FAKE_TASKS=str(tmp_path / "tasks.json"),
             VERDICT_TASK_OWNER="owner-x", VERDICT_TASK_PROJECT="proj-x")
    (tmp_path / "tasks.json").write_text("[]")
    e["tmp"] = str(tmp_path)
    return e


def set_tasks(env, tasks):
    open(env["FAKE_TASKS"], "w").write(json.dumps({"tasks": tasks}))


def run(env, sha, body, check_rc=True):
    e = {k: v for k, v in env.items() if k != "tmp"}
    r = subprocess.run([sys.executable, SCRIPT], input="push_build verdict %s: %s" % (sha, body),
                       env=e, capture_output=True, text=True)
    if check_rc:
        assert r.returncode == 0
    return r


def calls(env, verb):
    try:
        rows = [eval(l) for l in open(env["FAKE_ARGV"])]
    except OSError:
        return []
    return [a for a in rows if a[:2] == ["task", verb]]


def tag_of(argv):
    return argv[argv.index("--tag") + 1].split(",")


def task(i, plat, key, text="", step_tag=True):
    tags = ["verdict-red-" + plat, "defect"] + (["verdict-step-%s-%s" % (plat, key)] if step_tag else [])
    return {"id": i, "tags": tags, "text": text}


def test_a_new_red_files_task_with_three_tags(env):
    run(env, SHA1, L_AND)
    adds = calls(env, "add")
    assert len(adds) == 1 and not calls(env, "update")
    assert tag_of(adds[0]) == ["verdict-red-android", "defect", "verdict-step-android-delete_message_both_sides"]
    assert "delete_message_both_sides" in adds[0][2]


def test_b_same_step_new_sha_appends(env):
    set_tasks(env, [task(7, "android", "delete_message_both_sides", "old text " + SHA1[:12])])
    run(env, SHA2, L_AND)
    ups = calls(env, "update")
    assert not calls(env, "add") and len(ups) == 1
    assert ups[0][2] == "7" and ups[0][ups[0].index("--by") + 1] == "autobuild"
    new = ups[0][ups[0].index("--text") + 1]
    assert new.startswith("old text " + SHA1[:12] + "\n\nкрасный снова на " + SHA2[:12] + " ")
    assert new.count("красный снова") == 1


def test_c_same_sha_appends_nothing(env):
    set_tasks(env, [task(7, "android", "delete_message_both_sides", "x\n\nкрасный снова на " + SHA2[:12])])
    run(env, SHA2, L_AND)
    assert not calls(env, "add") and not calls(env, "update")


def test_d_different_step_same_platform_files_second(env):
    set_tasks(env, [task(7, "linux", "other_step", "t")])
    run(env, SHA2, L_MEDIA)
    adds = calls(env, "add")
    assert len(adds) == 1 and not calls(env, "update")
    assert "verdict-step-linux-media_send_images_multi" in tag_of(adds[0])


def test_e_legacy_task_gets_append(env):
    set_tasks(env, [task(5, "linux", "", "red SCENARIO=FAIL step=media_send_images_multi table", step_tag=False)])
    run(env, SHA2, L_MEDIA)
    assert not calls(env, "add")
    ups = calls(env, "update")
    assert len(ups) == 1 and ups[0][2] == "5"


def test_f_step_keys():
    # the script runs main() and sys.exit(0) on load: load it with empty stdin, catch the exit
    code = ("import sys,io,json,ast\n"
            "src=open(%r).read();sys.stdin=io.StringIO('')\n"
            "g={'__name__':'x'};exec(compile(src.rsplit('missing = [',1)[0],'v','exec'),g)\n"
            "print(json.dumps([g['step_key'](p) for p in json.loads(sys.argv[1])]))" % SCRIPT)
    parts = [L_MEDIA, L_WIN, L_AND, "LINUX FAIL no steps", "LINUX FAIL step=run", "LINUX FAIL step=Foo.Bar!", "X step=" + "a" * 80]
    e = dict(os.environ, VERDICT_TASK_LOG=os.devnull)
    r = subprocess.run([sys.executable, "-c", code, json.dumps(parts)], capture_output=True, text=True, env=e)
    assert json.loads(r.stdout) == ["media_send_images_multi", "agent_no_network", "delete_message_both_sides",
                                    "-", "run", "foobar", "a" * 60]


def test_g_first_green_close_line_on_every_open_task_once(env):
    set_tasks(env, [task(1, "linux", "a", "t1"), task(2, "linux", "b", "t2"), task(3, "windows", "c", "t3")])
    run(env, SHA1, "LINUX OK")
    ups = calls(env, "update")
    assert sorted(u[2] for u in ups) == ["1", "2"]
    assert all("зелёный вердикт на " + SHA1 in u[u.index("--text") + 1] for u in ups)
    run(env, SHA1, "LINUX OK")
    assert len(calls(env, "update")) == 2
    # the hub now holds the line (either wording): a later green adds nothing
    set_tasks(env, [task(1, "linux", "a", "t1\n\nзелёный вердикт на " + SHA1), task(2, "linux", "b", "t2\n\nзелёный ×2 на " + SHA1)])
    run(env, SHA2, "LINUX OK")
    assert len(calls(env, "update")) == 2


L_AUDIT = L_MEDIA + " audit=screen"


def test_k_screen_red_once_files_nothing(env):
    run(env, SHA1, L_AUDIT)
    assert not calls(env, "add") and not calls(env, "update")
    assert "red once" in open(env["VERDICT_TASK_LOG"]).read()


def test_l_screen_red_twice_in_a_row_files_one_audit_task(env):
    run(env, SHA1, L_AUDIT)
    run(env, SHA2, L_AUDIT)
    adds = calls(env, "add")
    assert len(adds) == 1 and not calls(env, "update")
    assert tag_of(adds[0]) == ["verdict-audit-linux", "defect", "verdict-step-linux-media_send_images_multi"]
    assert SHA1[:12] in adds[0][2] and SHA2[:12] in adds[0][2]


def test_m_screen_red_streak_is_per_step_and_broken_by_a_clean_run(env):
    run(env, SHA1, L_AUDIT)
    run(env, SHA2, "LINUX FAIL step=run GATE=1 REPEAT=20 SCENARIO=FAIL step=other_step table=x audit=screen")
    assert not calls(env, "add")
    run(env, SHA1, L_AUDIT)
    run(env, SHA2, "LINUX OK")
    run(env, SHA1, L_AUDIT)
    assert not calls(env, "add")


def test_n_screen_red_counts_the_platform_as_built(env):
    set_tasks(env, [task(1, "linux", "a", "t1")])
    run(env, SHA1, L_AUDIT)
    ups = calls(env, "update")
    assert len(ups) == 1 and ups[0][2] == "1"
    assert "зелёный вердикт на " + SHA1 in ups[0][ups[0].index("--text") + 1]


def test_o_built_without_a_scenario_is_not_red(env):
    run(env, SHA1, "WINDOWS OK step=- prune=ok scenario=none OK guest_release: sha=abc")
    assert not calls(env, "add") and not calls(env, "update")


def test_h_busy_no_change(env):
    run(env, SHA1, "LINUX BUSY")
    assert not calls(env, "add") and not calls(env, "update")
    assert "busy" in open(env["VERDICT_TASK_LOG"]).read()


def test_h_late_red_on_ancestor(env):
    repo = os.path.join(env["tmp"], "repo")
    g = lambda *a: subprocess.run(["git", "-C", repo, *a], check=True, capture_output=True, text=True).stdout.strip()
    os.makedirs(repo)
    g("init", "-q")
    for n in ("1", "2"):
        open(os.path.join(repo, "f"), "w").write(n)
        g("add", "f")
        g("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", n)
    child = g("rev-parse", "HEAD")
    parent = g("rev-parse", "HEAD~1")
    env["VERDICT_TASK_GIT_DIRS"] = repo
    run(env, child, "LINUX OK")
    run(env, parent, L_MEDIA)
    assert not calls(env, "add") and not calls(env, "update")
    assert "late red on ancestor" in open(env["VERDICT_TASK_LOG"]).read()


def test_i_exception_exits_zero(env):
    env["VERDICT_TASK_HUB"] = os.path.join(env["tmp"], "missing-hub")
    r = run(env, SHA1, L_AND, check_rc=False)
    assert r.returncode == 0
    assert "error:" in open(env["VERDICT_TASK_LOG"]).read()


def test_j_missing_env_stderr_exit0(env):
    del env["VERDICT_TASK_OWNER"]
    r = run(env, SHA1, L_AND)
    assert "VERDICT_TASK_OWNER" in r.stderr
    assert not calls(env, "add")
