# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_RETENTION_MODULE
# MODULE: test_guest_retention.py
# purpose: Test guest_retention.py against a fake guest_agent: protected and
#   candidate directories stay, a dry run deletes nothing, paths outside the
#   allowed roots are refused; old flutter_build hash dirs go, newest stay.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_GUEST_RETENTION_MODULE
import os
import shutil
import subprocess
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_retention as R  # noqa: E402

LISTING = "\n".join([
    "ITEM|C:\\bc-gb|100", "ITEM|C:\\bc-store|200", "ITEM|C:\\bc-gb-eb95|10",
    "ITEM|C:\\bc-zip-eb95|20", "ITEM|C:\\bc-old1|1000",
    "ITEM|C:\\bc-zip-old|2000",
    "ITEM|C:\\Windows\\Temp\\bc-guest\\input123|5",
    "ITEM|C:\\Windows\\Temp\\bc-guest\\input9.ps1|7",
    "ITEM|C:\\Windows\\System32|9", "ITEM|C:\\Users|9",
    "ITEM|C:\\Windows\\Temp\\bc-guest\\keepme|9",
]) + "\n"


class Fake:
    def __init__(self):
        self.scripts = []

    def guest_ps(self, script, timeout=0):
        self.scripts.append(script)
        if "@PATHS@" not in script and "Remove-Item" not in script:
            return 0, LISTING + "END|\n"
        import re
        paths = re.findall(r"'([^']*)'", script.split("@(", 1)[1])
        return 0, "".join(f"GONE|{p}\n" for p in paths)


def _run(monkeypatch, capsys, argv, fake=None):
    fake = fake or Fake()
    monkeypatch.setattr(R, "run_ps", fake.guest_ps)
    with pytest.raises(SystemExit) as e:
        R.main(argv)
    return fake, e.value.code, capsys.readouterr().out


CAND = ["--candidate", "bc-gb-eb95", "--candidate", "bc-zip-eb95"]


def test_dry_run_lists_only_deletable_and_deletes_nothing(monkeypatch, capsys):
    fake, code, out = _run(monkeypatch, capsys, CAND)
    assert code == 0
    assert "DRY guest_retention: n=4 bytes=3012" in out
    for kept in ("bc-gb-eb95", "bc-zip-eb95", "C:\\bc-gb\n", "bc-store",
                 "System32", "Users", "keepme"):
        assert kept not in out
    assert "C:\\bc-old1" in out and "input123" in out
    assert not any("Remove-Item" in s for s in fake.scripts)


def test_apply_deletes_exact_paths_without_masks(monkeypatch, capsys):
    fake, code, out = _run(monkeypatch, capsys, CAND + ["--apply"])
    assert code == 0
    assert "OK guest_retention: removed=4 freed=3012" in out
    delete = [s for s in fake.scripts if "Remove-Item" in s][0]
    assert "*" not in delete and "C:\\bc-old1" in delete
    assert "bc-store" not in delete and "bc-gb-eb95" not in delete


def test_keep_flag_protects_latest_target(monkeypatch, capsys):
    _, _, out = _run(monkeypatch, capsys, CAND + ["--keep", "bc-old1"])
    assert "bc-old1" not in out and "n=3" in out


def test_left_path_fails(monkeypatch, capsys):
    class Left(Fake):
        def guest_ps(self, script, timeout=0):
            rc, t = super().guest_ps(script, timeout)
            return rc, t.replace("GONE|C:\\bc-old1", "LEFT|C:\\bc-old1")
    _, code, out = _run(monkeypatch, capsys, CAND + ["--apply"], Left())
    assert code == 1 and "FAIL guest_retention: C:\\bc-old1 left" in out


def test_left_error_text_reaches_fail_line(monkeypatch, capsys):
    class Left(Fake):
        def guest_ps(self, script, timeout=0):
            rc, t = super().guest_ps(script, timeout)
            return rc, t.replace(
                "GONE|C:\\bc-old1",
                "LEFT|C:\\bc-old1|Access to the path is denied")
    _, code, out = _run(monkeypatch, capsys, CAND + ["--apply"], Left())
    assert code == 1
    assert "FAIL guest_retention: C:\\bc-old1 left: Access to the path " \
        "is denied" in out


def test_delete_script_collects_errors_and_retries():
    s = R.DELETE_SCRIPT
    assert "-ErrorVariable" in s and "SilentlyContinue -ErrorVariable" in s
    assert "$try -le 3" in s and "Start-Sleep -Seconds 3" in s
    assert "[Console]::OutputEncoding" in s and "'LEFT|' + $p + '|'" in s


@pytest.mark.parametrize("bad", [
    "C:\\Windows\\System32", "C:\\Users", "C:\\bc-old\\sub",
    "C:\\Windows\\Temp\\other", "D:\\bc-x", "C:\\bc-..\\Windows",
    "C:\\Windows\\Temp\\bc-guest\\x"])
def test_outside_roots_rejected(bad):
    assert not R.allowed(bad)
    with pytest.raises(R.G.GuestError):
        R.check_deletable(bad, R.keep_set([], []))


def test_protected_rejected_even_if_listed():
    keep = R.keep_set(["bc-gb-eb95"], [])
    for p in ("C:\\bc-gb", "C:\\BC-STORE", "c:/bc-gb-eb95"):
        with pytest.raises(R.G.GuestError, match="protected"):
            R.check_deletable(p, keep)
    R.check_deletable("C:\\bc-old1", keep)


# ---- (a) no guest file: the script rides on the command line ----

class FakeAgent:
    """Stands in for G.agent; records guest-exec commands, runs no guest."""
    def __init__(self, listing=LISTING):
        self.listing = listing
        self.cmds = []

    def __call__(self, cmd, timeout=120):
        import base64
        self.cmds.append(cmd)
        if cmd["execute"] == "guest-exec":
            a = cmd["arguments"]["arg"]
            script = base64.b64decode(a[a.index("-EncodedCommand") + 1]
                                      ).decode("utf-16-le")
            self.last = script
            return {"pid": len(self.cmds)}
        import re
        if "Remove-Item" in self.last:
            out = "".join(f"GONE|{p}\n" for p in re.findall(
                r"'([^']*)'", self.last.split("@(", 1)[1]))
        else:
            out = self.listing + "END|\n"
        return {"exited": True, "exitcode": 0,
                "out-data": base64.b64encode(out.encode()).decode()}


def _no_files(monkeypatch, agent):
    def boom(*a, **k):
        raise AssertionError("guest file operation")
    monkeypatch.setattr(R.G, "agent", agent)
    for name in ("guest_write", "guest_ps", "guest_mkdirs", "guest_read"):
        monkeypatch.setattr(R.G, name, boom)


def test_script_goes_encoded_with_no_guest_file(monkeypatch, capsys):
    agent = FakeAgent()
    _no_files(monkeypatch, agent)
    with pytest.raises(SystemExit) as e:
        R.main(CAND + ["--apply"])
    assert e.value.code == 0
    assert "OK guest_retention: removed=4" in capsys.readouterr().out
    execs = [c for c in agent.cmds if c["execute"] == "guest-exec"]
    assert len(execs) == 2
    for c in execs:
        assert c["arguments"]["arg"][-2] == "-EncodedCommand"
        assert "-File" not in c["arguments"]["arg"]
        assert c["arguments"]["capture-output"] is True


def test_long_delete_list_is_split_under_command_line_limit(monkeypatch,
                                                            capsys):
    many = "\n".join(f"ITEM|C:\\bc-old{i:05d}{'x' * 40}|1" for i in range(900))
    agent = FakeAgent(many + "\n")
    _no_files(monkeypatch, agent)
    with pytest.raises(SystemExit) as e:
        R.main(["--apply"])
    assert e.value.code == 0
    assert "removed=900" in capsys.readouterr().out
    execs = [c for c in agent.cmds if c["execute"] == "guest-exec"]
    assert len(execs) > 2
    for c in execs:
        a = c["arguments"]
        assert len(a["path"]) + sum(len(x) + 1 for x in a["arg"]) < 32767


def test_single_script_over_limit_is_refused():
    with pytest.raises(R.G.GuestError, match="too long"):
        R.run_ps("x" * 20000)


# ---- (b) protected paths survive every flag ----

@pytest.mark.parametrize("p", [
    "C:\\bc-gb", "C:\\bc-store", "C:\\bc-04", "C:\\tree", "C:\\store",
    "c:/BC-04", "C:\\Tree\\", "C:\\store\\sub\\x", "C:\\bc-04\\a"])
def test_protected_set_and_inside(p):
    assert R.is_protected(p)
    with pytest.raises(R.G.GuestError, match="protected"):
        R.check_deletable(p, R.keep_set([], []))


def test_protected_never_listed_or_deleted(monkeypatch, capsys):
    listing = LISTING + "ITEM|C:\\bc-04|50\nITEM|C:\\tree|60\n" \
        "ITEM|C:\\store|70\nITEM|C:\\BC-04\\inner|80\n"
    agent = FakeAgent(listing)
    _no_files(monkeypatch, agent)
    with pytest.raises(SystemExit):
        R.main(CAND + ["--apply"])
    assert "bc-04" not in agent.last and "tree" not in agent.last
    assert "C:\\bc-old1" in agent.last


def test_check_runs_right_before_deletion(monkeypatch, capsys):
    agent = FakeAgent()
    _no_files(monkeypatch, agent)
    monkeypatch.setattr(R, "select", lambda items, keep: [("C:\\bc-04", 1)])
    with pytest.raises(SystemExit) as e:
        R.main(["--apply"])
    assert e.value.code == 1
    assert "protected" in capsys.readouterr().out
    assert sum(1 for c in agent.cmds if c["execute"] == "guest-exec") == 1


# ---- (c) dry run changes nothing and reports ----

def test_dry_run_lines_and_no_delete_exec(monkeypatch, capsys):
    agent = FakeAgent()
    _no_files(monkeypatch, agent)
    with pytest.raises(SystemExit) as e:
        R.main(CAND)
    out = capsys.readouterr().out.splitlines()
    assert e.value.code == 0
    assert "1000 C:\\bc-old1" in out and "2000 C:\\bc-zip-old" in out
    assert out[-1] == "DRY guest_retention: n=4 bytes=3012"
    execs = [c for c in agent.cmds if c["execute"] == "guest-exec"]
    assert len(execs) == 1 and "Remove-Item" not in agent.last


# ---- sharing violations: SKIPPED, then FAIL after MAX_LOCK_TICKS runs ----

LOCKED = "C:\\bc-old1"
SHARING = ("The process cannot access the file 'C:\\bc-old1\\flatpak\\vendor"
           "\\rustc.tar.xz' because it is being used by another process.")


def _locked_run(monkeypatch, capsys, state, why):
    class Left(Fake):
        def guest_ps(self, script, timeout=0):
            rc, t = super().guest_ps(script, timeout)
            return rc, t.replace(f"GONE|{LOCKED}", f"LEFT|{LOCKED}|{why}")
    return _run(monkeypatch, capsys,
                CAND + ["--apply", "--state", str(state)], Left())


def test_sharing_violation_first_tick_is_skipped(monkeypatch, capsys,
                                                 tmp_path):
    _, code, out = _locked_run(monkeypatch, capsys, tmp_path / "s.json",
                               SHARING)
    assert code == 2
    assert "SKIPPED guest_retention:" in out and LOCKED in out
    assert "being used by another process" in out and "tick=1" in out


def test_fourth_consecutive_tick_fails(monkeypatch, capsys, tmp_path):
    st = tmp_path / "s.json"
    for n in (1, 2, 3):
        _, code, out = _locked_run(monkeypatch, capsys, st, SHARING)
        assert code == 2 and f"tick={n}" in out
    _, code, out = _locked_run(monkeypatch, capsys, st, SHARING)
    assert code == 1 and "FAIL guest_retention:" in out and LOCKED in out


def test_other_error_fails_at_once(monkeypatch, capsys, tmp_path):
    _, code, out = _locked_run(monkeypatch, capsys, tmp_path / "s.json",
                               "Access to the path is denied")
    assert code == 1 and "FAIL guest_retention:" in out


def test_lock_gone_resets_counter(monkeypatch, capsys, tmp_path):
    st = tmp_path / "s.json"
    for _ in range(3):
        _locked_run(monkeypatch, capsys, st, SHARING)
    _, code, out = _run(monkeypatch, capsys,
                        CAND + ["--apply", "--state", str(st)])
    assert code == 0
    _, code, out = _locked_run(monkeypatch, capsys, st, SHARING)
    assert code == 2 and "tick=1" in out


RU = ('Процесс не может получить доступ к файлу "C:\\bc-old1\\x.tar.xz", '
      'так как этот файл используется другим процессом.')


def test_ru_message_with_hresult_is_skipped(monkeypatch, capsys, tmp_path):
    _, code, out = _locked_run(monkeypatch, capsys, tmp_path / "s.json",
                               RU + " hresult=0x80070020")
    assert code == 2 and "SKIPPED guest_retention:" in out


def test_ru_message_only_is_skipped(monkeypatch, capsys, tmp_path):
    _, code, out = _locked_run(monkeypatch, capsys, tmp_path / "s.json", RU)
    assert code == 2 and "SKIPPED guest_retention:" in out


def test_other_hresult_other_text_fails(monkeypatch, capsys, tmp_path):
    _, code, out = _locked_run(monkeypatch, capsys, tmp_path / "s.json",
                               "Отказано в доступе hresult=0x80070005")
    assert code == 1 and "FAIL guest_retention:" in out


def test_hresult_alone_is_sharing_violation():
    assert R.is_sharing_violation("xyz hresult=0x80070020")
    assert not R.is_sharing_violation("xyz hresult=0x80070005")


# ---- (e) old source-id cores under C:\bc-store\core\<target> go, newest stay ----

STORE = "\n".join([
    "STOREITEM|C:\\bc-store\\core\\x86_64-pc-windows-gnu\\aa11|100|2026-12-01T08:00:00",
    "STOREITEM|C:\\bc-store\\core\\x86_64-pc-windows-gnu\\bb22|110|2026-12-01T09:00:00",
    "STOREITEM|C:\\bc-store\\core\\x86_64-pc-windows-gnu\\cc33|120|2026-12-01T10:00:00",
    "STOREITEM|C:\\bc-store\\core\\x86_64-pc-windows-gnu\\dd44|130|2026-12-01T11:00:00",
    "STOREITEM|C:\\bc-store\\core\\x86_64-pc-windows-gnu\\ee55|140|2026-12-01T12:00:00",
    "STOREITEM|C:\\bc-store\\core\\aarch64-linux-android\\ff66|150|2026-12-01T07:00:00",
]) + "\n"


def test_store_listing_keeps_newest_per_target():
    items, store, _ = R.parse_listing(LISTING + STORE)
    assert len(items) == 11 and len(store) == 6
    todo = R.select_store(store)
    # newest three x86_64 ids (ee55, dd44, cc33) and the only aarch64 id stay
    assert todo == [("C:\\bc-store\\core\\x86_64-pc-windows-gnu\\bb22", 110),
                    ("C:\\bc-store\\core\\x86_64-pc-windows-gnu\\aa11", 100)]


def test_store_core_depth_exact():
    for good in ("C:\\bc-store\\core\\x86_64-pc-windows-gnu\\9301",
                 "c:/bc-store/core/some-target/id"):
        assert R.is_store_core(good)
        R.check_deletable(good, R.keep_set([], []))  # must not raise
    for bad in ("C:\\bc-store", "C:\\bc-store\\core",
                "C:\\bc-store\\core\\x86_64-pc-windows-gnu",
                "C:\\bc-store\\core\\x86_64-pc-windows-gnu\\id\\deeper",
                "C:\\bc-store\\other\\id"):
        assert not R.is_store_core(bad)
        with pytest.raises(R.G.GuestError):
            R.check_deletable(bad, R.keep_set([], []))


def test_store_delete_is_exact_path(monkeypatch, capsys):
    fake = Fake()

    def with_store(script, timeout=0):
        if "@PATHS@" not in script and "Remove-Item" not in script:
            return 0, LISTING + STORE + "END|\n"  # list script: not recorded
        return Fake.guest_ps(fake, script, timeout)  # records the delete itself

    monkeypatch.setattr(R, "run_ps", with_store)
    with pytest.raises(SystemExit) as e:
        R.main(CAND + ["--apply"])
    out = capsys.readouterr().out
    assert e.value.code == 0
    assert "removed=6 freed=3222" in out
    deletes = [s for s in fake.scripts if "Remove-Item" in s]
    assert len(deletes) == 1
    assert "aa11" in deletes[0] and "bb22" in deletes[0]
    for kept in ("cc33", "dd44", "ee55", "ff66"):
        assert kept not in deletes[0]


# ---- (f) old hash dirs under E:\bc-gb\.dart_tool\flutter_build ----

FB = "E:\\bc-gb\\.dart_tool\\flutter_build"
FB_C = "C:\\bc-gb\\.dart_tool\\flutter_build"


def _fb(n, size=100):
    return "".join(f"FBITEM|{FB}\\h{i}|{size}|2026-12-0{i + 1}T10:00:00\n"
                   for i in range(n))


def _fb_run(monkeypatch, capsys, listing, argv):
    fake = Fake()

    def ps(script, timeout=0):
        if "@PATHS@" not in script and "Remove-Item" not in script:
            return 0, listing + "END|\n"
        return Fake.guest_ps(fake, script, timeout)

    monkeypatch.setattr(R, "run_ps", ps)
    with pytest.raises(SystemExit) as e:
        R.main(argv)
    return fake, e.value.code, capsys.readouterr().out


def test_five_flutter_build_dirs_two_oldest_deleted(monkeypatch, capsys):
    # listed out of order: selection is by time, not by listing order
    lines = _fb(5).splitlines(True)
    listing = "".join([lines[3], lines[0], lines[4], lines[2], lines[1]])
    _, code, out = _fb_run(monkeypatch, capsys, listing, ["--apply"])
    assert code == 0 and "removed=2 freed=200" in out
    fake, code, out = _fb_run(monkeypatch, capsys, listing, [])
    assert code == 0 and "DRY guest_retention: n=2 bytes=200" in out
    assert f"{FB}\\h0" in out and f"{FB}\\h1" in out
    for kept in ("h2", "h3", "h4"):
        assert f"{FB}\\{kept}" not in out
    fake, _, _ = _fb_run(monkeypatch, capsys, listing, ["--apply"])
    delete = [s for s in fake.scripts if "Remove-Item" in s][0]
    assert f"{FB}\\h0" in delete and f"{FB}\\h1" in delete
    assert "h2" not in delete and "*" not in delete


@pytest.mark.parametrize("n", [0, 1, 3])
def test_three_or_fewer_flutter_build_dirs_not_listed(monkeypatch, capsys, n):
    _, code, out = _fb_run(monkeypatch, capsys, _fb(n), [])
    assert code == 0 and "DRY guest_retention: n=0 bytes=0" in out
    assert "flutter_build" not in out


@pytest.mark.parametrize("bad", [
    "C:\\bc-gb\\build", "E:\\bc-gb\\build", FB, FB + "\\",
    "C:\\bc-gb\\.dart_tool", "E:\\bc-gb\\.dart_tool",
    "C:\\bc-gb", "E:\\bc-gb", FB_C, FB_C + "\\h1", FB_C + "\\abc",
    "E:\\bc-gb\\.dart_tool\\flutter_build\\h1\\deep", FB + "\\..\\x", FB + "\\a\\b", FB + "\\a..b",
    FB + "\\h*", FB + "\\h?", "C:\\bc-gb\\.dart_tool\\other\\h1",
    "D:\\bc-gb\\.dart_tool\\flutter_build\\h1"])
def test_flutter_build_recheck_refuses_outside_paths(bad):
    assert not R.is_flutter_build_dir(bad)
    with pytest.raises(R.G.GuestError):
        R.check_deletable(bad, R.keep_set([], []))


def test_flutter_build_good_path_ok_but_kept_newest_refused():
    good = FB + "\\abc123"
    assert R.is_flutter_build_dir(good)
    R.check_deletable(good, R.keep_set([], []))
    with pytest.raises(R.G.GuestError, match="protected"):
        R.check_deletable(good, R.keep_set([], []) | {R._norm(good)})


def test_crafted_flutter_build_path_never_reaches_guest(monkeypatch, capsys):
    agent = FakeAgent()
    _no_files(monkeypatch, agent)
    monkeypatch.setattr(R, "select_flutter_build", lambda fb: (
        [(FB + "\\..\\build", 1), (FB, 1)], set()))
    with pytest.raises(SystemExit) as e:
        R.main(["--apply"])
    assert e.value.code == 1 and "refusing" in capsys.readouterr().out
    assert sum(1 for c in agent.cmds if c["execute"] == "guest-exec") == 1


def test_listed_non_child_flutter_build_entries_ignored(monkeypatch, capsys):
    listing = _fb(5) + f"FBITEM|{FB}\\h0\\deep|1|2026-01-01T00:00:00\n" \
        "FBITEM|C:\\bc-gb\\build|1|2026-01-01T00:00:00\n"
    _, code, out = _fb_run(monkeypatch, capsys, listing, [])
    assert "n=2 bytes=200" in out and "deep" not in out and "bc-gb\\build" not in out


def test_flutter_build_lock_is_skipped_and_other_classes_unchanged(
        monkeypatch, capsys, tmp_path):
    locked = f"{FB}\\h0"
    fake = Fake()

    def ps(script, timeout=0):
        if "@PATHS@" not in script and "Remove-Item" not in script:
            return 0, LISTING + _fb(5) + "END|\n"
        rc, t = Fake.guest_ps(fake, script, timeout)
        return rc, t.replace(f"GONE|{locked}", f"LEFT|{locked}|{SHARING}")

    monkeypatch.setattr(R, "run_ps", ps)
    with pytest.raises(SystemExit) as e:
        R.main(CAND + ["--apply", "--state", str(tmp_path / "s.json")])
    out = capsys.readouterr().out
    assert e.value.code == 2 and "SKIPPED guest_retention:" in out
    assert locked in out and "tick=1" in out
    # the other classes (C:\\bc-*, Temp input*) went in the same run
    delete = [s for s in fake.scripts if "Remove-Item" in s][0]
    assert "C:\\bc-old1" in delete and "input123" in delete


def test_e_drive_listing_only_flutter_build_children_selected(monkeypatch,
                                                             capsys):
    # listing mixes the E: tree, its parents, the C: junction path and the
    # C: copy of the hash dirs; only the two oldest E: children may go.
    extra = "".join([
        "FBITEM|E:\\bc-gb|1|2026-01-01T00:00:00\n",
        "FBITEM|E:\\bc-gb\\.dart_tool|1|2026-01-01T00:00:00\n",
        f"FBITEM|{FB}|1|2026-01-01T00:00:00\n",
        "FBITEM|E:\\bc-gb\\build|1|2026-01-01T00:00:00\n",
        "FBITEM|C:\\bc-gb|1|2026-01-01T00:00:00\n",
        f"FBITEM|{FB_C}\\h0|1|2026-01-01T00:00:00\n",
        "ITEM|E:\\bc-gb|5\nITEM|E:\\cargo-target|5\n",
    ])
    listing = _fb(5) + extra
    fake, code, out = _fb_run(monkeypatch, capsys, listing, ["--apply"])
    assert code == 0 and "removed=2 freed=200" in out
    delete = [s for s in fake.scripts if "Remove-Item" in s][0]
    assert f"{FB}\\h0" in delete and f"{FB}\\h1" in delete
    for never in ("E:\\bc-gb'", "E:\\bc-gb\\.dart_tool'", f"{FB}'",
                  "E:\\bc-gb\\build", "C:\\bc-gb", "cargo-target", "h2",
                  "h3", "h4"):
        assert never not in delete


def test_e_bc_gb_is_protected_like_c_junction():
    for p in ("E:\\bc-gb", "e:/BC-GB", "E:\\bc-gb\\build",
              "E:\\bc-gb\\.dart_tool", "C:\\bc-gb"):
        assert R.is_protected(p)
        with pytest.raises(R.G.GuestError):
            R.check_deletable(p, R.keep_set([], []))


def test_c_drive_flutter_build_child_is_not_deletable():
    assert not R.is_flutter_build_dir(FB_C + "\\h1")
    with pytest.raises(R.G.GuestError):
        R.check_deletable(FB_C + "\\h1", R.keep_set([], []))
    assert R.select_flutter_build(
        [(f"{FB_C}\\h{i}", 1, f"2026-12-0{i + 1}T00:00:00")
         for i in range(6)]) == ([], set())


def test_listing_script_reads_flutter_build_from_e():
    # behaviour: the script that goes to the guest is what the Fake receives
    seen = []

    def ps(script, timeout=0):
        seen.append(script)
        return 0, ""

    old = R.run_ps
    R.run_ps = ps
    try:
        with pytest.raises(SystemExit):
            R.main([])
    finally:
        R.run_ps = old
    listing = [s for s in seen if "FBITEM" in s][0]
    assert "E:\\bc-gb\\.dart_tool\\flutter_build" in listing
    assert "C:\\bc-gb\\.dart_tool" not in listing


# ---- profile volume (C:\ProfileDisk\Users\<user>) and E: build locations ----

import datetime as _dt  # noqa: E402
import re as _re  # noqa: E402

GIB = 1024 ** 3
PT = "C:\\ProfileDisk\\Users\\advtest1\\AppData\\Local\\Temp"
PD = "C:\\ProfileDisk\\Users\\advtest1\\AppData\\Local\\CrashDumps"
UT = "E:\\bc-guest\\usertemp"
NOW = "2026-12-05T15:00:00"
OLD = "2026-12-05T08:00:00"      # 7 h before NOW
NEW = "2026-12-05T13:00:00"      # 2 h before NOW


def _profile_listing(free=5 * GIB, items=(), user="advtest1", extra=""):
    top = "Local\\Microsoft=300000000;Local\\CrashDumps=5"
    rows = [f"NOW|{NOW}", f"PROFILE|{user}|{free}|{20 * GIB}|777|{top}"]
    rows += [f"TEMPITEM|{p}|{sz}|{mt}|{fl}" for p, sz, mt, fl in items]
    return "\n".join(rows) + "\n" + extra


class ProfFake:
    """Fake guest: listing = LISTING + profile text; records every script."""
    def __init__(self, listing, left=(), skip=(), free_after=None):
        self.listing, self.left, self.skip = listing, set(left), set(skip)
        self.free_after = free_after if free_after is not None else 5 * GIB
        self.scripts, self.profile_deleted = [], []

    def guest_ps(self, script, timeout=0):
        self.scripts.append(script)
        if "$quick = $true" in script:
            return 0, _profile_listing(free=self.free_after) + "END|\n"
        if "Get-Item -LiteralPath $p" in script:
            body = script.split("foreach ($p in @(", 1)[1].split(")) {", 1)[0]
            paths = _re.findall(r"'([^']*)'", body)
            out = ""
            for p in paths:
                if p in self.skip:
                    out += f"SKIP|{p}\n"
                elif p in self.left:
                    out += f"LEFT|{p}|used by another process\n"
                else:
                    self.profile_deleted.append(p)
                    out += f"GONE|{p}\n"
            return 0, out
        if "Remove-Item" in script:
            paths = _re.findall(r"'([^']*)'", script.split("@(", 1)[1])
            return 0, "".join(f"GONE|{p}\n" for p in paths)
        return 0, LISTING + self.listing + "END|\n"


def _prof(monkeypatch, capsys, argv, fake):
    monkeypatch.setattr(R, "run_ps", fake.guest_ps)
    with pytest.raises(SystemExit) as e:
        R.main(argv)
    return e.value.code, capsys.readouterr().out


def test_profile_line_parsed_from_listing(monkeypatch, capsys):
    fake = ProfFake(_profile_listing())
    code, out = _prof(monkeypatch, capsys, CAND, fake)
    assert code == 0
    assert (f"PROFILE guest_retention: advtest1 free={5 * GIB} "
            f"total={20 * GIB} temp=777 "
            "top=[Local\\Microsoft=300000000,Local\\CrashDumps=5]") in out


def test_profile_script_enumerates_users_and_longest_volume_prefix():
    s = R.PROFILE_SCRIPT
    assert "advtest1" not in s and "C:\\ProfileDisk\\Users" in s
    assert "Win32_Volume" in s and "Sort-Object { $_.Name.Length } -Descending" in s
    assert "Get-PSDrive C" in s and "CrashDumps" in s


def test_temp_older_than_6h_deleted_newer_and_root_kept(monkeypatch, capsys):
    items = [(PT + "\\old.tmp", 100, OLD, "-"),
             (PT + "\\newdir", 50, NEW, "-"),
             (PD + "\\a.dmp", 400, OLD, "-"),
             (PD + "\\b.dmp", 8, NEW, "-"),
             (PT, 1, OLD, "-"),                       # the root itself
             (PT + "\\sub\\deep.tmp", 1, OLD, "-"),   # not a direct child
             (PD + "\\notes.txt", 1, OLD, "-")]       # not a dump
    fake = ProfFake(_profile_listing(items=items))
    code, out = _prof(monkeypatch, capsys, CAND + ["--apply"], fake)
    assert code == 0
    assert sorted(fake.profile_deleted) == sorted(
        [PT + "\\old.tmp", PD + "\\a.dmp"])
    assert "temp_removed=2 temp_freed=500 temp_locked=0" in out
    assert "OK guest_retention: removed=6 freed=3512 " in out


def test_temp_dry_run_deletes_nothing(monkeypatch, capsys):
    fake = ProfFake(_profile_listing(items=[(PT + "\\old.tmp", 100, OLD, "-")]))
    code, out = _prof(monkeypatch, capsys, CAND, fake)
    assert code == 0 and "100 " + PT + "\\old.tmp" in out
    assert "DRY guest_retention: n=5 bytes=3112" in out
    assert fake.profile_deleted == []


def test_reparse_point_in_temp_is_skipped(monkeypatch, capsys):
    items = [(PT + "\\link", 0, OLD, "R"), (PT + "\\real", 10, OLD, "-")]
    fake = ProfFake(_profile_listing(items=items))
    code, out = _prof(monkeypatch, capsys, CAND + ["--apply"], fake)
    assert code == 0
    assert fake.profile_deleted == [PT + "\\real"]
    assert not any("link" in s and "@(" in s and "Get-Item" in s
                   for s in fake.scripts)


def test_guest_side_guard_skip_is_counted_not_failure(monkeypatch, capsys):
    items = [(PT + "\\d", 10, OLD, "-")]
    fake = ProfFake(_profile_listing(items=items), skip=[PT + "\\d"])
    code, out = _prof(monkeypatch, capsys, CAND + ["--apply"], fake)
    assert code == 0 and "temp_removed=0" in out and "temp_skipped=1" in out
    ps = R.PROFILE_DELETE_SCRIPT
    assert "ReparsePoint" in ps and "Split-Path -Parent" in ps
    assert "Remove-Item" in ps and "*" not in ps.replace("*[", "")


def test_locked_temp_file_counted_and_run_still_ok(monkeypatch, capsys):
    items = [(PT + "\\locked.tmp", 10, OLD, "-"), (PT + "\\ok.tmp", 20, OLD, "-")]
    fake = ProfFake(_profile_listing(items=items), left=[PT + "\\locked.tmp"])
    code, out = _prof(monkeypatch, capsys, CAND + ["--apply"], fake)
    assert code == 0
    assert "OK guest_retention:" in out
    assert "temp_removed=1 temp_freed=20 temp_locked=1" in out


def test_warn_when_profile_volume_below_1gib_after_cleanup(monkeypatch, capsys):
    items = [(PT + "\\old.tmp", 100, OLD, "-")]
    fake = ProfFake(_profile_listing(free=GIB - 1, items=items),
                    free_after=GIB - 7)
    code, out = _prof(monkeypatch, capsys, CAND + ["--apply"], fake)
    assert code == 0
    assert f"WARN guest_retention: advtest1 profile volume free={GIB - 7} " \
        "< 1GiB" in out


def test_no_warn_when_free_is_enough(monkeypatch, capsys):
    fake = ProfFake(_profile_listing(free=GIB))
    code, out = _prof(monkeypatch, capsys, CAND + ["--apply"], fake)
    assert code == 0 and "WARN" not in out


def test_existing_ok_prefix_unchanged_without_profile_work(monkeypatch, capsys):
    fake = ProfFake("")
    code, out = _prof(monkeypatch, capsys, CAND + ["--apply"], fake)
    assert code == 0
    assert "OK guest_retention: removed=4 freed=3012 temp_removed=0 " \
        "temp_freed=0 temp_locked=0" in out


@pytest.mark.parametrize("bad", [
    PT, PD, PT + "\\a\\b", PT + "\\..\\x", PD + "\\a.txt", PT + "\\*",
    "C:\\ProfileDisk\\Users\\x\\AppData\\Roaming\\a", UT, UT + "\\a\\b",
    "E:\\bc-guest\\tmp", "E:\\bc-guest\\logs\\a"])
def test_profile_guard_refuses(bad):
    assert not R.is_profile_entry(bad)
    with pytest.raises(R.G.GuestError):
        R.check_profile_deletable(bad)


def test_usertemp_old_entries_deleted_root_never(monkeypatch, capsys):
    items = [(UT + "\\old", 7, OLD, "-"), (UT + "\\new", 7, NEW, "-"),
             (UT + "\\lnk", 0, OLD, "R"), (UT, 1, OLD, "-")]
    fake = ProfFake(_profile_listing(items=items))
    code, out = _prof(monkeypatch, capsys, CAND + ["--apply"], fake)
    assert code == 0 and fake.profile_deleted == [UT + "\\old"]
    assert "temp_removed=1 temp_freed=7" in out
    assert "usertemp" in R.PROFILE_DELETE_SCRIPT


def test_e_tmp_input_cleaned_and_e_roots_protected(monkeypatch, capsys):
    extra = ("ITEM|E:\\bc-guest\\tmp\\input77|40\n"
             "ITEM|E:\\bc-guest\\tmp\\keep|1\n"
             "ITEM|E:\\bc-guest\\logs|1\nITEM|E:\\bc-guest|1\n")
    fake = ProfFake("")
    fake.listing = extra
    code, out = _prof(monkeypatch, capsys, CAND + ["--apply"], fake)
    assert code == 0
    delete = [s for s in fake.scripts if "Remove-Item" in s][0]
    assert "E:\\bc-guest\\tmp\\input77" in delete
    for nope in ("tmp\\keep", "logs", "'E:\\bc-guest'"):
        assert nope not in delete
    for root in ("E:\\bc-store", "E:\\bc-guest", "E:\\bc-store\\core",
                 "E:\\bc-guest\\tmp", "E:\\bc-guest\\usertemp"):
        assert R.is_protected(root)
        with pytest.raises(R.G.GuestError):
            R.check_deletable(root, R.keep_set([], []))
    R.check_deletable("E:\\bc-guest\\tmp\\input77", R.keep_set([], []))


def _core(drive, target, i, mt):
    return (f"{drive}:\\bc-store\\core\\{target}\\id{i}", 10 + i,
            f"2026-12-0{mt}T10:00:00")


def test_e_store_keeps_newest_three_per_target():
    store = [_core("E", "win", i, i + 1) for i in range(5)]
    todo = [p for p, _ in R.select_store(store)]
    assert todo == ["E:\\bc-store\\core\\win\\id1",
                    "E:\\bc-store\\core\\win\\id0"] or \
        sorted(todo) == ["E:\\bc-store\\core\\win\\id0",
                         "E:\\bc-store\\core\\win\\id1"]


def test_c_store_all_old_once_e_has_core_for_target():
    store = ([_core("C", "win", i, i + 1) for i in range(3)]
             + [_core("C", "linux", i, i + 1) for i in range(3)]
             + [_core("E", "win", 0, 5)])
    todo = sorted(p for p, _ in R.select_store(store))
    assert todo == sorted(f"C:\\bc-store\\core\\win\\id{i}" for i in range(3))
    # without an E: core the old keep-newest rule still holds for C:
    assert R.select_store([_core("C", "win", i, i + 1) for i in range(3)]) == []
    for p in todo + ["E:\\bc-store\\core\\win\\id0"]:
        R.check_deletable(p, R.keep_set([], []))
    for bad in ("E:\\bc-store\\core\\win", "E:\\bc-store\\core\\win\\a\\b",
                "E:\\bc-store", "E:\\bc-store\\core\\..\\x\\y"):
        with pytest.raises(R.G.GuestError):
            R.check_deletable(bad, R.keep_set([], []))


# ---- completeness of a listing is the END| line, not the exit code ----

REAL_TAIL = ("TEMPITEM|C:\\ProfileDisk\\Users\\vdiproftest7\\AppData\\Local"
             "\\Temp\\wmsetup.log|10|" + OLD + "|-\n"
             "PROFILE|vdiproftest7|6684741632|67591204864|0|\n")


def _rc_run(monkeypatch, capsys, rc, text):
    def ps(script, timeout=0):
        return rc, text
    monkeypatch.setattr(R, "run_ps", ps)
    with pytest.raises(SystemExit) as e:
        R.main(CAND)
    return e.value.code, capsys.readouterr().out


def test_rc1_with_full_listing_and_end_marker_is_not_a_failure(
        monkeypatch, capsys):
    text = LISTING + f"NOW|{NOW}\n" + REAL_TAIL + "END|\n"
    code, out = _rc_run(monkeypatch, capsys, 1, text)
    assert code == 0 and "listing failed" not in out
    assert "1000 C:\\bc-old1" in out and "DRY guest_retention:" in out
    assert "vdiproftest7" in out
    now, profs, items, roams = R.parse_profile(text)
    assert profs[0][0] == "vdiproftest7" and len(items) == 1


def test_rc0_without_end_marker_fails(monkeypatch, capsys):
    code, out = _rc_run(monkeypatch, capsys, 0, LISTING + f"NOW|{NOW}\n"
                        + REAL_TAIL)
    assert code == 1 and "listing failed rc=0" in out


def test_rc1_without_end_marker_fails_with_rc(monkeypatch, capsys):
    code, out = _rc_run(monkeypatch, capsys, 1, LISTING + f"NOW|{NOW}\n"
                        + REAL_TAIL)
    assert code == 1 and "listing failed rc=1" in out
    assert "vdiproftest7" in out   # the tail is kept


def test_end_marker_must_be_last_line():
    assert R.has_end("a\nEND|\r\n\n") and not R.has_end("END|\nPROFILE|x")
    assert not R.has_end("")


def test_scripts_end_with_marker_as_last_statement():
    assert R.PROFILE_SCRIPT.rstrip().splitlines()[-1] == "'END|'"


def test_roam_helpers():
    assert R.is_roam_profile("D:\\Users\\advtest1")
    assert not R.is_roam_profile("D:\\Users\\advtest1\\Documents")
    assert not R.is_roam_profile("D:\\Users")
    assert not R.is_roam_profile("C:\\Users\\advtest1")
    R.check_profile_deletable("D:\\Users\\advtest1")
    with pytest.raises(R.G.GuestError):
        R.check_profile_deletable("D:\\Users\\advtest1\\Documents")
    with pytest.raises(R.G.GuestError):
        R.check_profile_deletable("D:\\Users")


def test_select_roam_stale_only():
    now = R._parse_time("2026-12-05T12:00:00")
    roams = [
        ("D:\\Users\\advtest1", 2394000000, "2026-10-07T23:59:04"),
        ("D:\\Users\\vdiproftest4", 72000000, "2026-10-07T23:59:04"),
        ("D:\\Users\\freshy", 1000, "2026-12-04T10:00:00"),
        ("D:\\Users\\junk\\sub", 1000, "2026-01-01T00:00:00"),
    ]
    out = R.select_roam(now, roams, ["vdiproftest4"])
    assert [p for p, _ in out] == ["D:\\Users\\advtest1"]


ROAM_LISTING = "\n".join([
    "ITEM|C:\\bc-old1|1000",
    "NOW|2026-12-05T12:00:00",
    "PROFILE|vdiproftest4|100|2000|0|",
    "DUSER|D:\\Users\\advtest1|2394000000|2026-10-07T23:59:04",
    "DUSER|D:\\Users\\vdiproftest4|72000000|2026-10-07T23:59:04",
    "DUSER|D:\\Users\\freshy|1000|2026-12-04T10:00:00",
    "END|",
]) + "\n"


class RoamFake(Fake):
    def guest_ps(self, script, timeout=0):
        self.scripts.append(script)
        if "@PATHS@" not in script and "Remove-Item" not in script:
            return 0, ROAM_LISTING
        import re
        paths = re.findall(r"'([^']*)'", script.split("@(", 1)[1])
        return 0, "".join(f"GONE|{p}\n" for p in paths)


def test_stale_roaming_profile_dry_and_apply(monkeypatch, capsys):
    fake, code, out = _run(monkeypatch, capsys, CAND, fake=RoamFake())
    assert code == 0
    assert "D:\\Users\\advtest1" in out
    assert "D:\\Users\\vdiproftest4" not in out
    assert "D:\\Users\\freshy" not in out
    assert not any("Remove-Item" in s for s in fake.scripts)

    fake, code, out = _run(monkeypatch, capsys, CAND + ["--apply"],
                           fake=RoamFake())
    assert code == 0 and "removed=" in out
    deletes = [s for s in fake.scripts if "Remove-Item" in s]
    assert any("D:\\Users\\advtest1" in s for s in deletes)
    assert not any("vdiproftest4" in s for s in deletes)
    assert not any("freshy" in s for s in deletes)


def test_roam_script_structure():
    ps = R.PROFILE_SCRIPT
    assert "D:\\Users" in ps and "DUSER|" in ps
    assert "SKIPPROFILE|" in ps
    assert ps.rstrip().splitlines()[-1] == "'END|'"


def _delete_guard_skips(parents):
    """Run the delete script's parent guard in local pwsh for each parent
    path; -> {parent: True when the guard answers SKIP}."""
    pwsh = shutil.which("pwsh") or ("/snap/bin/pwsh" if os.path.exists("/snap/bin/pwsh") else None)
    if not pwsh:
        pytest.skip("pwsh not installed")
    line = next(l for l in R.PROFILE_DELETE_SCRIPT.splitlines() if l.strip().startswith("if ($par "))
    cond = line.strip()[len("if ("):line.strip().index(") { 'SKIP|'")]
    body = "".join("$par = '%s'; if (%s) { 'SKIP' } else { 'PASS' }\n" % (p, cond) for p in parents)
    out = subprocess.run([pwsh, "-NoProfile", "-NonInteractive", "-Command", body],
                         capture_output=True, text=True, timeout=60).stdout.split()
    assert len(out) == len(parents), out
    return {p: o == "SKIP" for p, o in zip(parents, out)}


def test_delete_guard_lets_roam_dirs_and_temp_entries_through():
    skips = _delete_guard_skips([
        "D:\\Users",                                   # parent of D:\Users\<user>
        "C:\\ProfileDisk\\Users\\u1\\AppData\\Local\\Temp",
        "E:\\bc-guest\\usertemp",
        "D:\\Users\\advtest1",                       # would delete Documents itself
        "D:\\",
        "C:\\Users",
        "C:\\ProfileDisk\\Users\\u1\\AppData\\Local",
    ])
    assert not skips["D:\\Users"]
    assert not skips["C:\\ProfileDisk\\Users\\u1\\AppData\\Local\\Temp"]
    assert not skips["E:\\bc-guest\\usertemp"]
    assert skips["D:\\Users\\advtest1"]
    assert skips["D:\\"]
    assert skips["C:\\Users"]
    assert skips["C:\\ProfileDisk\\Users\\u1\\AppData\\Local"]


# ---- locked input<N>.ps1 whose host owner is gone: stop its holder ----

def _dead_pid():
    p = subprocess.Popen([sys.executable, "-c", "pass"])
    p.wait()
    return p.pid


def _owner_run(monkeypatch, capsys, tmp_path, pid, delete_again_gone=True,
               extra_procs=()):
    import re
    tmp = "E:\\bc-guest\\tmp"
    path = f"{tmp}\\input{pid}.ps1"
    other = f"{tmp}\\input{pid + 1}.ps1"
    why = "hresult=0x80070020"
    log = {"stops": [], "deletes": []}
    procs = [(111, "powershell.exe",
              f"powershell -File {path} -x"),
             (222, "powershell.exe", f"powershell -File {other}"),
             (333, "cmd.exe", f"cmd /c {path}")] + list(extra_procs)

    def ps(script, timeout=0):
        if "Stop-Process" in script:
            log["stops"].append(script)
            return 0, "CHECKED\n"
        if "@PATHS@" not in script and "Remove-Item" not in script:
            return 0, f"ITEM|{path}|5\nEND|\n"
        paths = re.findall(r"'([^']*)'", script.split("@(", 1)[1].split(
            ")", 1)[0])
        log["deletes"].append(paths)
        if len(log["deletes"]) == 1 or not delete_again_gone:
            return 0, "".join(f"LEFT|{p}|{why}\n" for p in paths)
        return 0, "".join(f"GONE|{p}\n" for p in paths)

    monkeypatch.setattr(R, "run_ps", ps)
    monkeypatch.setattr(R, "_list_guest_procs", lambda: procs)
    with pytest.raises(SystemExit) as e:
        R.main(["--apply", "--state", str(tmp_path / "s.json")])
    return log, e.value.code, capsys.readouterr().out, path


def test_dead_owner_holder_stopped_and_deleted_again(monkeypatch, capsys,
                                                     tmp_path):
    pid = _dead_pid()
    log, code, out, path = _owner_run(monkeypatch, capsys, tmp_path, pid)
    assert code == 0 and "OK guest_retention:" in out
    assert f"STOPPED guest_retention: {path} holder=powershell.exe:111 " \
           f"owner={pid} gone" in out
    assert out.count("STOPPED") == 1
    assert len(log["stops"]) == 1 and "111" in log["stops"][0]
    assert "222" not in log["stops"][0] and "333" not in log["stops"][0]
    assert len(log["deletes"]) == 2 and log["deletes"][1] == [path]


def test_dead_owner_still_left_keeps_tick_logic(monkeypatch, capsys,
                                                tmp_path):
    pid = _dead_pid()
    log, code, out, path = _owner_run(monkeypatch, capsys, tmp_path, pid,
                                      delete_again_gone=False)
    assert code == 2 and "tick=1" in out and "STOPPED" in out


def test_live_owner_is_never_touched(monkeypatch, capsys, tmp_path):
    log, code, out, path = _owner_run(monkeypatch, capsys, tmp_path,
                                      os.getpid())
    assert code == 2 and "tick=1" in out
    assert log["stops"] == [] and len(log["deletes"]) == 1
    assert "STOPPED" not in out


def test_holder_naming_other_input_file_is_not_stopped(monkeypatch, capsys,
                                                       tmp_path):
    pid = _dead_pid()
    def only_other(*a, **k):
        return [(222, "powershell.exe",
                 f"powershell -File E:\\bc-guest\\tmp\\input{pid + 1}.ps1"),
                (444, "powershell.exe",
                 f"powershell -File E:\\bc-guest\\tmp\\input{pid}.ps1x")]
    monkeypatch.setattr(R, "_list_guest_procs", only_other)
    tmp = "E:\\bc-guest\\tmp"
    path = f"{tmp}\\input{pid}.ps1"
    stops = []

    def ps(script, timeout=0):
        if "Stop-Process" in script:
            stops.append(script)
            return 0, "CHECKED\n"
        if "Remove-Item" not in script:
            return 0, f"ITEM|{path}|5\nEND|\n"
        return 0, f"LEFT|{path}|hresult=0x80070020\n"
    monkeypatch.setattr(R, "run_ps", ps)
    with pytest.raises(SystemExit) as e:
        R.main(["--apply", "--state", str(tmp_path / "s.json")])
    out = capsys.readouterr().out
    assert e.value.code == 2 and stops == [] and "STOPPED" not in out
