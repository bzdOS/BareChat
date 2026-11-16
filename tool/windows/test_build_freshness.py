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
import pytest
import os
import re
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


def test_exe_relinked_is_a_build():
    ok, fresh, _ = F.judge({"barechat.exe": NEW, "data/app.so": OLD}, START)
    assert ok and fresh == ["barechat.exe"]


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
    assert F.judge({"barechat.exe": edge}, START)[0]
    assert not F.judge({"barechat.exe": edge - timedelta(seconds=1)}, START)[0]


def test_build_ps1_names_the_same_witnesses():
    here = os.path.dirname(os.path.abspath(__file__))
    src = open(os.path.join(here, "build.ps1"), encoding="utf-8").read()
    m = re.search(r'^\$bundleFiles = @\((.*?)\)\s*$', src, re.M)
    assert m, "build.ps1 has no $bundleFiles list"
    names = tuple(s.replace("\\", "/") for s in re.findall(r'"([^"]+)"',
                                                           m.group(1)))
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


def test_build_runs_with_workdir_and_policy_bypass():
    src = open(GB.__file__).read()
    assert "-WorkDir " in src
    assert "Bypass" in open(GB.G.__file__).read()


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
