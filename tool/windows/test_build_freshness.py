# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_BUILD_FRESHNESS_MODULE
# MODULE: test_build_freshness.py
# purpose: Test the freshness rule (build_freshness.judge) and that build.ps1
#   uses the same witness list.
# intent: Each test sets one fact (Dart-only edit, nothing rebuilt, core dll
#   alone, missing exe) and expects exactly the matching verdict; the script
#   test fails while build.ps1 still names a different file set.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_BUILD_FRESHNESS_MODULE
import json
import pytest
import os
import re
import shutil
import subprocess
import sys
from datetime import datetime, timedelta, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import build_freshness as F  # noqa: E402

START = datetime(2026, 11, 16, 12, 0, 0, tzinfo=timezone.utc)
OLD = START - timedelta(hours=11)
NEW = START + timedelta(seconds=90)


def test_dart_only_edit_is_a_build():
    ok, fresh, _ = F.judge({"barechat.exe": OLD, "data/app.so": NEW}, START)
    assert ok and fresh == ["data/app.so"]


def test_exe_fresh_app_so_stale_fails_naming_app_so_and_age():
    ok, fresh, why = F.judge({"barechat.exe": NEW, "data/app.so": OLD}, START)
    assert not ok and "data/app.so" in why and "39600 s" in why


def test_exe_fresh_app_so_absent_fails():
    ok, _, why = F.judge({"barechat.exe": NEW, "data/app.so": None}, START)
    assert not ok and "data/app.so" in why and "absent" in why


def test_both_fresh_ok_without_kernel_blob():
    ok, fresh, _ = F.judge({"barechat.exe": NEW, "data/app.so": NEW,
                            "data/flutter_assets/kernel_blob.bin": None}, START)
    assert ok and fresh == ["barechat.exe", "data/app.so"]


def test_both_untouched_allow_up_to_date_ok_else_fails():
    m = {"barechat.exe": OLD, "data/app.so": OLD}
    ok, fresh, _ = F.judge(m, START, allow_up_to_date=True)
    assert ok and fresh == []
    assert not F.judge(m, START)[0]


def test_stale_app_so_with_fresh_exe_fails_even_with_allow_up_to_date():
    assert not F.judge({"barechat.exe": NEW, "data/app.so": OLD}, START,
                       allow_up_to_date=True)[0]


def test_parse_verify_reuse_does_not_rescue_half_built_bundle():
    assert not B.parse_verify(_report(exe=NEW, so=OLD), START, "abc",
                              allow_reuse=True)[0]


def test_nothing_written_fails():
    ok, fresh, why = F.judge({"barechat.exe": OLD, "data/app.so": OLD}, START)
    assert not ok and fresh == [] and "nothing rebuilt" in why


def test_core_dll_alone_is_not_a_build():
    ok, _, _ = F.judge({"barechat.exe": OLD, "data/app.so": OLD,
                        "barechat_core.dll": NEW}, START)
    assert not ok


def test_missing_exe_fails_even_if_payload_fresh():
    ok, _, why = F.judge({"barechat.exe": None, "data/app.so": NEW}, START)
    assert not ok and "missing" in why


def test_debug_kernel_blob_counts():
    ok, fresh, _ = F.judge({"barechat.exe": OLD,
                            "data/flutter_assets/kernel_blob.bin": NEW}, START)
    assert ok and fresh == ["data/flutter_assets/kernel_blob.bin"]


def test_slack_boundary():
    edge = START - timedelta(seconds=2)
    assert F.judge({"barechat.exe": edge, "data/app.so": edge}, START)[0]
    late = edge - timedelta(seconds=1)
    assert not F.judge({"barechat.exe": late, "data/app.so": late}, START)[0]


@pytest.mark.skipif(shutil.which("pwsh") is None, reason="no local pwsh")
def test_build_ps1_names_the_same_witnesses():
    # PowerShell's own parser finds the `$bundleFiles = ...` statement in
    # build.ps1 and evaluates it; the resulting list must be the judge's list.
    here = os.path.dirname(os.path.abspath(__file__))
    driver = (
        "$ast = [System.Management.Automation.Language.Parser]::ParseFile("
        "$env:BUILD_PS1, [ref]$null, [ref]$null)\n"
        "$a = $ast.Find({ param($n) $n -is [System.Management.Automation.Language."
        "AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$bundleFiles' }, $true)\n"
        "if (-not $a) { exit 3 }\n"
        "Invoke-Expression $a.Extent.Text\n"
        "ConvertTo-Json -Compress -InputObject @($bundleFiles)\n")
    r = subprocess.run(["pwsh", "-NoProfile", "-NonInteractive", "-Command", driver],
                       capture_output=True, text=True, timeout=120,
                       env=dict(os.environ, BUILD_PS1=os.environ.get(
                           "BUILD_PS1", os.path.join(here, "build.ps1"))))
    assert r.returncode == 0, (r.stdout, r.stderr)
    names = tuple(n.replace("\\", "/") for n in json.loads(r.stdout))
    assert names == F.WITNESSES


# ---- guest_build.parse_verify: the same rule on the guest's report text

import guest_build as B  # noqa: E402


def _report(exe=NEW, so=NEW, dll="1", mark="1"):
    iso = lambda d: "ABSENT" if d is None else d.isoformat().replace("+00:00", "Z")  # noqa: E731
    return "\n".join([f"M|barechat.exe|{iso(exe)}", f"M|data/app.so|{iso(so)}",
                      "M|data/flutter_assets/kernel_blob.bin|ABSENT",
                      "SHA|ab12", f"DLL|{dll}", f"MARK|{mark}"])


def test_verify_accepts_a_good_report():
    assert B.parse_verify(_report(), START, "abc")[0] is True


def test_verify_rejects_stale_exe_even_with_fresh_app_so():
    # after the directory is emptied the exe must be new as well
    assert B.parse_verify(_report(exe=OLD), START, "abc")[0] is False


def test_verify_rejects_other_revision():
    ok, why, _ = B.parse_verify(_report(mark="0"), START, "abc")
    assert not ok and "not this revision" in why


def test_verify_rejects_missing_dll():
    assert B.parse_verify(_report(dll="0"), START, "abc")[0] is False


# --- libwebrtc zip stage (guest_build) -------------------------------------
import guest_build as GB  # noqa: E402


def test_webrtc_script_targets_vendored_path_and_checks_sha():
    s = GB.webrtc_script("C:\\tree", "C:\\store\\z.zip")
    assert "third_party\\flutter_webrtc\\third_party\\downloads\\libwebrtc-win-x64-release.zip" in s
    assert "Get-FileHash" in s and "mismatch" in s


def test_webrtc_verdicts():
    assert GB.parse_webrtc("WEBRTC|present\n", "")[0]
    ok, why = GB.parse_webrtc("WEBRTC|copied|abc\n", "x")
    assert ok and "abc" in why
    ok, why = GB.parse_webrtc("WEBRTC|missing\n", "")
    assert not ok and "--webrtc-zip" in why and "no --webrtc-zip given" in why
    ok, why = GB.parse_webrtc("WEBRTC|missing\n", "C:\\z.zip")
    assert not ok and "not found" in why
    assert not GB.parse_webrtc("WEBRTC|mismatch|a|b\n", "x")[0]
    assert not GB.parse_webrtc("", "x")[0]


class _Stop(Exception):
    pass


def _build_script(monkeypatch, *extra):
    """Run guest_build.run_build with a fake guest; return the build.ps1
    invocation it sends (the fake stops the run right after capturing it)."""
    sent = []

    def fake_ps(script, timeout=1800):
        sent.append(script)
        if "build.ps1" in script:
            raise _Stop()
        if "WEBRTC" in script:
            return 0, "WEBRTC|copied|abc\n"
        return 0, "2026-11-17T05:00:00.0000000Z"

    monkeypatch.setattr(GB, "ps", fake_ps)
    monkeypatch.setattr(GB.P, "git", lambda *a: b"0123456789abcdef0123\n")
    monkeypatch.setattr(GB.P, "push_core", lambda ns: "core (1 pushed, 0 skipped)")
    monkeypatch.setattr(GB.P, "push_tree", lambda ns: "tree 3 changed/9")
    # the fake git has no core_source_id.cmake to read the prune dirs from
    monkeypatch.setattr(GB, "core_source_dirs",
                        lambda repo, commit: ["native/barechat_core"])
    monkeypatch.setattr(GB, "timed", lambda name, fn: fn())
    a = GB.make_parser().parse_args(
        ["--rev", "HEAD", "--core-id", "cid", "--publish-dir", "", *extra])
    with pytest.raises(_Stop):
        GB.run_build(a)
    return [x for x in sent if "build.ps1" in x][0]


def test_build_runs_with_workdir_and_passes_allow_up_to_date_unless_clean(monkeypatch):
    warm = _build_script(monkeypatch)
    assert "-WorkDir 'E:\\bc-gb'" in warm and "-AllowUpToDate" in warm
    cold = _build_script(monkeypatch, "--clean")
    assert "-WorkDir 'E:\\bc-gb'" in cold and "-AllowUpToDate" not in cold


def test_guest_script_is_started_with_policy_bypass(monkeypatch):
    execs = []

    def fake_exec(path, args, timeout):
        execs.append((path, " ".join(args)))
        if len(execs) == 1:
            raise _Stop()
        return 0

    monkeypatch.setattr(GB.G, "guest_tmp", lambda: "C:\\t")
    monkeypatch.setattr(GB.G, "guest_mkdirs", lambda p: None)
    monkeypatch.setattr(GB.G, "guest_write", lambda p, b: None)
    monkeypatch.setattr(GB.G, "_exec", fake_exec)
    with pytest.raises(_Stop):
        GB.G.guest_ps("exit 0\n")
    assert "-ExecutionPolicy Bypass -File" in execs[0][1]
    assert "-ExecutionPolicy Bypass" in " ".join(
        GB.G.encoded_ps_payload("x", "powershell")["arguments"]["arg"])


def test_parse_utc_offset_already_present_and_long_fraction():
    from build_freshness import parse_utc
    want = parse_utc("2026-11-16T08:43:45.028439Z")
    assert parse_utc("2026-11-16T08:43:45.0284390+00:00+00:00") == want
    assert parse_utc("2026-11-16T08:43:45.0284390+00:00Z") == want
    assert parse_utc("2026-11-16T08:43:45.0284390Z") == want


@pytest.mark.parametrize("frac", ["", ".5", ".040818", ".0284390"])
@pytest.mark.parametrize("zone", ["", "Z", "+00:00", "Z+00:00", "+00:00Z",
                                  "+00:00+00:00", "ZZ"])
def test_parse_utc_every_marker_and_fraction_combination(frac, zone):
    from build_freshness import parse_utc
    got = parse_utc("2026-11-16T08:45:44" + frac + zone)
    want = int((frac or ".").ljust(7, "0")[1:7])
    assert got.utcoffset().total_seconds() == 0
    assert (got.hour, got.minute, got.second, got.microsecond) == (8, 45, 44, want)


def test_parse_utc_rejects_garbage():
    from build_freshness import parse_utc
    with pytest.raises(ValueError):
        parse_utc("yesterday")


def test_clean_script_covers_build_and_flutter_cache_inside_guest_dir():
    s = GB.clean_script("C:\\tree")
    assert "'build'" in s and "'.dart_tool\\flutter_build'" in s
    assert "StartsWith($root" in s and "exit 2" in s
    assert "C:\\tree" in s and s.count("Remove-Item") == 2


def test_stale_witness_failure_names_mtime_and_start():
    from build_freshness import parse_utc
    start = parse_utc("2026-11-16T09:00:00Z")
    text = ("M|barechat.exe|2026-11-16T09:05:00.0000000Z\n"
            "M|data/app.so|2026-11-16T08:00:00.0000000Z\n"
            "M|data/flutter_assets/kernel_blob.bin|ABSENT\n"
            "SHA|ab\nDLL|1\nMARK|1\n")
    ok, why, _ = GB.parse_verify(text, start, "abc")
    assert not ok and "2026-11-16T08:00:00" in why and "2026-11-16T09:00:00" in why


# --- incremental build: reuse is allowed only with the revision inside app.so

def test_reuse_accepts_untouched_bundle_of_this_revision():
    ok, why, sha = B.parse_verify(_report(exe=OLD, so=OLD), START, "abc",
                                  allow_reuse=True)
    assert ok and "reused" in why and sha == "ab12"


def test_reuse_rejects_untouched_bundle_of_another_revision():
    ok, why, _ = B.parse_verify(_report(exe=OLD, so=OLD, mark="0"), START, "abc",
                                allow_reuse=True)
    assert not ok and "not this revision" in why


def test_reuse_still_needs_an_exe_and_the_core_dll():
    assert not B.parse_verify(_report(exe=None, so=OLD), START, "abc", True)[0]
    assert not B.parse_verify(_report(exe=OLD, so=OLD, dll="0"), START, "abc", True)[0]


def test_strict_mode_unchanged_untouched_bundle_still_fails():
    assert not B.parse_verify(_report(exe=OLD, so=OLD), START, "abc")[0]


def test_package_output_parsed_and_garbage_rejected():
    out = ("Archive: C:\\bc-gb\\barechat-windows-x64-1.0.1.zip\nSize: 5 bytes, 3 entries\n"
           "SHA256: " + "a" * 64 + "\n")
    assert B.parse_package(out) == ("C:/bc-gb/barechat-windows-x64-1.0.1.zip", "a" * 64)
    assert B.parse_package("Archive: x\nSHA256: nothex\n") is None
    assert B.parse_package("") is None


def test_stage_line_has_started_at_and_seconds():
    t = datetime(2026, 11, 17, 5, 0, 1, tzinfo=timezone.utc)
    assert B.stage_line("build", t, 12.34) == "stage build started_at=2026-11-17T05:00:01Z seconds=12.3"


def test_package_script_targets_release_dir_and_outdir():
    s = B.package_script("C:\\bc-gb")
    assert "package.ps1" in s and "-ReleaseDir" in s and "-OutDir" in s


@pytest.mark.skipif(shutil.which("pwsh") is None, reason="no local pwsh")
def test_build_ps1_declares_the_allow_up_to_date_switch():
    # the guest build passes -AllowUpToDate (test above); build.ps1 must accept
    # it as a switch parameter, which PowerShell's parser reports
    here = os.path.dirname(os.path.abspath(__file__))
    driver = (
        "$ast = [System.Management.Automation.Language.Parser]::ParseFile("
        "$env:BUILD_PS1, [ref]$null, [ref]$null)\n"
        "$ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath + "
        "'|' + $_.StaticType.Name }\n")
    r = subprocess.run(["pwsh", "-NoProfile", "-NonInteractive", "-Command", driver],
                       capture_output=True, text=True, timeout=120,
                       env=dict(os.environ, BUILD_PS1=os.environ.get(
                           "BUILD_PS1", os.path.join(here, "build.ps1"))))
    assert r.returncode == 0, r.stderr
    assert "AllowUpToDate|SwitchParameter" in r.stdout.split()


# --- host delivery: one latest directory, replaced by the next run

def test_two_publishes_leave_one_build_with_second_origin(tmp_path):
    dest = str(tmp_path / "windows-release-latest")
    t1 = datetime(2026, 11, 17, 5, 0, 0, tzinfo=timezone.utc)
    t2 = datetime(2026, 11, 17, 6, 0, 0, tzinfo=timezone.utc)
    B.publish_latest(dest, b"first", "b-1.0.1.zip", "aaaaaaaaaaaa", t1)
    B.publish_latest(dest, b"second!", "b-1.0.2.zip", "bbbbbbbbbbbb", t2)
    assert sorted(os.listdir(dest)) == ["ORIGIN.txt", "b-1.0.2.zip"]
    import hashlib
    o = open(os.path.join(dest, "ORIGIN.txt")).read()
    assert "sha=bbbbbbbbbbbb" in o and "2026-11-17T06:00:00Z" in o
    assert hashlib.sha256(b"second!").hexdigest() in o and "aaaa" not in o
    assert sorted(os.listdir(tmp_path)) == ["windows-release-latest"]


def test_publish_replaces_a_symlink_without_touching_its_target(tmp_path):
    old = tmp_path / "windows-eb956ffa-release"
    old.mkdir()
    (old / "keep.zip").write_bytes(b"x")
    dest = tmp_path / "windows-release-latest"
    dest.symlink_to(old.name)
    t = datetime(2026, 11, 17, 5, 0, 0, tzinfo=timezone.utc)
    B.publish_latest(str(dest), b"new", "n.zip", "cccccccccccc", t)
    assert not dest.is_symlink() and sorted(os.listdir(dest)) == ["ORIGIN.txt", "n.zip"]
    assert os.listdir(old) == ["keep.zip"]


def test_store_and_webrtc_defaults_do_not_depend_on_a_build_directory():
    assert B.DEFAULT_GUEST_STORE == "E:/bc-store"
    assert B.DEFAULT_WEBRTC_ZIP == "E:/bc-store/libwebrtc-win-x64-release.zip"
    assert "bc-gb" not in B.DEFAULT_WEBRTC_ZIP
    a = B.make_parser().parse_args(["--rev", "x"])
    assert a.webrtc_zip == B.DEFAULT_WEBRTC_ZIP and a.guest_store == B.DEFAULT_GUEST_STORE


def test_default_publish_dir_from_a_worktree_is_in_the_canon(tmp_path):
    import subprocess
    canon = tmp_path / "canon"
    wt = tmp_path / "throwaway-tree"
    g = ["git", "-c", "user.name=t", "-c", "user.email=t@t"]
    subprocess.run(g + ["init", "-q", str(canon)], check=True)
    subprocess.run(g + ["-C", str(canon), "commit", "-q", "--allow-empty",
                        "-m", "x"], check=True)
    subprocess.run(g + ["-C", str(canon), "worktree", "add", "-q", "-b", "w",
                        str(wt)], check=True)
    want = os.path.join(os.path.realpath(canon), ".bundles",
                        "windows-release-latest")
    assert os.path.realpath(GB.default_publish_dir(str(wt))) == want
    assert os.path.realpath(GB.default_publish_dir(str(canon))) == want


def test_ps_asks_again_when_the_agent_is_only_busy(monkeypatch):
    calls = []

    def fake(script, timeout):
        calls.append(1)
        if len(calls) < 3:
            raise GB.G.GuestError("virsh qemu-agent-command: error: Guest agent "
                                  "is not responding: Guest agent not available for now")
        return 0, "done"
    monkeypatch.setattr(GB.G, "guest_ps", fake)
    monkeypatch.setattr(GB.time, "sleep", lambda s: None)
    assert GB.ps("x") == (0, "done") and len(calls) == 3


def test_ps_does_not_hide_other_agent_errors(monkeypatch):
    def fake(script, timeout):
        raise GB.G.GuestError("something else")
    monkeypatch.setattr(GB.G, "guest_ps", fake)
    monkeypatch.setattr(GB.time, "sleep", lambda s: None)
    with pytest.raises(GB.G.GuestError):
        GB.ps("x")


def test_inputs_unchanged_needs_both_pushes_empty():
    core0 = "core 9a7c710f ok (0 pushed, 2 unchanged, sha256 checked by guest)"
    core1 = "core 9a7c710f ok (1 pushed, 1 unchanged, sha256 checked by guest)"
    tree0 = "tree 00b1b1c4123d 0 changed/2650 verified"
    tree2 = "tree 00b1b1c4123d 2 changed/2650 verified"
    assert GB.inputs_unchanged(core0, tree0)
    assert not GB.inputs_unchanged(core1, tree0)
    assert not GB.inputs_unchanged(core0, tree2)
    assert not GB.inputs_unchanged(None, None)
