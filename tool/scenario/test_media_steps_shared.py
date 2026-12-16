# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""The media steps of the Linux, Windows and Android harnesses come from one file: tool/scenario/media_steps.json.

Behavioural: every list below is what the harness itself builds its steps from (Linux: the real step functions of
wl_scenario.sh run in bash with stubs; Windows: Scenario.steps; Android: Runner.plan), every fixture parameter is read
from what the harness really writes. No source file is searched as text.
Run: python3 -m pytest -q -p no:cacheprovider tool/scenario/test_media_steps_shared.py
"""
import hashlib
import json
import os
import subprocess
import sys
import types

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
for sub in ("linux", "windows", "android_scenario"):
    sys.path.insert(0, os.path.join(TOOL, sub))
import wl_media  # noqa: E402
import stand_media  # noqa: E402
import stand_scenario  # noqa: E402
import media_fixtures as mf  # noqa: E402
import scenario  # noqa: E402

with open(os.path.join(HERE, "media_steps.json"), encoding="utf-8") as _f:
    SHARED = json.load(_f)
PLATFORMS = ("linux", "windows", "android")
CANON = [s["name"] for s in SHARED["steps"]]
LARGE = [s["name"] for s in SHARED["steps"] if s.get("optional") == "large"]
RUN = "r7"


def excluded(platform):
    return {e["step"] for e in SHARED["exceptions"] if e["platform"] == platform}


def expected(platform):
    """The shared list minus the platform's declared exceptions, in the platform's declared order."""
    ex = excluded(platform)
    return [n for n in SHARED["platform_order"][platform] if n not in ex]


# ---- what each harness really builds ------------------------------------------------------------------------
LINUX_DRIVER = r'''
set -u
SCN="$1"; here="$2"
fns="$(mktemp)"
for f in media_recv_steps media_send_steps media_send_large_steps media_offline_steps; do
  sed -n "/^$f() {/,/^}/p" "$SCN"
done >"$fns"
sed -n '/^media_kinds() {/p' "$SCN" >>"$fns"
out="$(mktemp -d)"; log="$out/log"; run=R1; ua=ua; ub=ub; rid='!r:x'; media_on="${MEDIA_ON:-1}"; tokB=/t/b; LARGE_WAIT_S=300
python3() { if [ "${2:-}" = kinds ]; then command python3 "$@"; else cat >/dev/null; echo "OK stub"; fi; }
peer() { echo 2048; }
pw_of() { echo pw; }
wait_text() { return 0; }
: >"$out/rec"
shot() { :; }
say() { :; }
sleep() { SECONDS=$((SECONDS + 10)); }
fail() { echo "FAILCALLED $*" >>"$out/rec"; exit 1; }
step() { echo "STEP $1" >>"$out/rec"; }
media_send_fail_evidence() { :; }
media_net_cut() { :; }
media_net_restore() { :; }
send_a() { :; }
sem_has() { return 0; }
waiting_needle() { echo w; }
. "$fns"
media_recv_steps >/dev/null 2>&1
media_send_steps >/dev/null 2>&1
media_send_large_steps >/dev/null 2>&1
media_offline_steps >/dev/null 2>&1
cat "$out/rec"
rm -rf "$fns" "$out"
'''


def linux_steps(env=None):
    e = dict(os.environ, MEDIA_ON="1")
    e.pop("WL_MEDIA_LARGE", None)
    e.update(env or {})
    r = subprocess.run(["bash", "-c", LINUX_DRIVER, "x", os.path.join(TOOL, "linux", "wl_scenario.sh"),
                        os.path.join(TOOL, "linux")], capture_output=True, text=True, env=e, timeout=120)
    assert r.returncode == 0, r.stderr
    assert "FAILCALLED" not in r.stdout, r.stdout
    return [l.split(" ", 1)[1] for l in r.stdout.splitlines() if l.startswith("STEP ")]


def windows_steps(env):
    """Scenario.steps names after the base steps, under the given environment."""
    old = {k: os.environ.get(k) for k in ("STAND_MEDIA", "SCENARIO_MEDIA_LARGE", "STAND_AGENT")}
    try:
        for k in old:
            os.environ.pop(k, None)
        os.environ["STAND_AGENT"] = "0"   # the agent steps sit inside the base block
        os.environ.update(env)
        sc = stand_scenario.Scenario.__new__(stand_scenario.Scenario)
        sc.rows = []
        names = [n for n, _ in sc.steps()]
    finally:
        for k, v in old.items():
            os.environ.pop(k, None)
            if v is not None:
                os.environ[k] = v
    return names[len(stand_scenario.STEPS):]


def android_steps(env):
    s = scenario.Runner.__new__(scenario.Runner)
    s.peer_env = env
    s.rooms = {}
    return [p["name"] for p in scenario.Runner.plan(s) if p["name"].startswith("media_")]


def harness_steps(platform):
    if platform == "linux":
        return linux_steps()
    if platform == "windows":
        return windows_steps({})
    return android_steps({})


# ---- the shared file itself -----------------------------------------------------------------------------------
def test_every_exception_has_a_reason_and_names_a_real_platform_and_step():
    assert SHARED["exceptions"]
    for e in SHARED["exceptions"]:
        assert e["platform"] in PLATFORMS, e
        assert e["step"] in CANON, e
        assert isinstance(e["reason"], str) and e["reason"].strip(), e
    keys = [(e["platform"], e["step"]) for e in SHARED["exceptions"]]
    assert len(keys) == len(set(keys))


@pytest.mark.parametrize("platform", PLATFORMS)
def test_declared_order_is_the_shared_list_minus_exceptions(platform):
    order = SHARED["platform_order"][platform]
    assert len(order) == len(set(order))
    assert sorted(order) == sorted(set(CANON) - excluded(platform))


def test_shared_steps_are_unique_and_canonical_order_has_the_known_steps():
    assert len(CANON) == len(set(CANON))
    for k in ("file", "archive", "nonlatin", "image", "image_exif", "images_multi", "video", "voice", "video_note",
              "sticker"):
        assert "media_recv_" + k in CANON and "media_send_" + k in CANON
    for n in ("media_recv_file_large", "media_send_file_large", "media_offline_send", "media_cancel_upload"):
        assert n in CANON


# ---- each harness gives exactly the shared list minus its exceptions ---------------------------------------------
@pytest.mark.parametrize("platform", PLATFORMS)
def test_harness_builds_exactly_the_shared_list_minus_its_exceptions(platform):
    assert harness_steps(platform) == expected(platform)
    assert set(harness_steps(platform)) == set(CANON) - excluded(platform)


# START_ANDROID_KIND_LISTS
# purpose: The Android fixture's kind lists (recv, send, app send, large) are what the shared file declares
#   for Android minus its exceptions, in the declared order - never a literal copied next to the schema.
# input: tool/scenario/media_steps.json and tool/android_scenario/media_fixtures.py.
# output: one assertion per list; a literal that contradicts the schema (a kind declared as an exception
#   still expected) turns it red.
# sideEffects: none.
# END_ANDROID_KIND_LISTS
def test_android_kind_lists_are_the_shared_order_minus_exceptions():
    steps = {s["name"]: s for s in SHARED["steps"]}
    order = expected("android")

    def kinds(direction, large=False, app=None):
        return [steps[n]["kind"] for n in order
                if steps[n]["direction"] == direction
                and (steps[n].get("optional") == "large") == large
                and (app is None or (steps[n]["kind"] in SHARED["app_flow_kinds"]) == app)]

    assert mf.KINDS == kinds("recv")
    assert mf.SEND_KINDS == kinds("send", app=False)
    assert mf.APP_SEND_KINDS == kinds("send", app=True)
    assert mf.LARGE_KINDS == kinds("send", large=True)


def test_linux_has_the_old_large_name_gone_and_the_canonical_one():
    got = linux_steps()
    assert "media_send_large" not in got and "media_send_file_large" in got


def test_large_steps_off_switches_remove_exactly_the_large_steps():
    for platform, got in (("linux", linux_steps({"WL_MEDIA_LARGE": "0"})),
                          ("windows", windows_steps({"SCENARIO_MEDIA_LARGE": "0"})),
                          ("android", android_steps({"SCENARIO_MEDIA_LARGE": "0"}))):
        assert got == [n for n in expected(platform) if n not in LARGE], platform


def test_media_off_switches_remove_every_media_step():
    assert linux_steps({"MEDIA_ON": "0"}) == []
    assert windows_steps({"STAND_MEDIA": "0"}) == []
    assert android_steps({"SCENARIO_MEDIA": "0"}) == []


def test_linux_kinds_verb_prints_the_recv_and_send_lists():
    for direction in ("recv", "send"):
        r = subprocess.run([sys.executable, os.path.join(TOOL, "linux", "wl_media.py"), "kinds", direction],
                           capture_output=True, text=True, timeout=30)
        want = [n[len("media_%s_" % direction):] for n in expected("linux")
                if n.startswith("media_%s_" % direction) and n not in LARGE]
        assert r.stdout.split() == want


# ---- fixture parameters of each harness equal the shared values --------------------------------------------------
def _templ(kind, platform, i=1):
    return SHARED["kinds"][kind]["names"][platform].format(run=RUN, i=i)


LINUX_KINDS = [k for k in SHARED["kinds"] if k != "file_large"]


@pytest.mark.parametrize("kind", LINUX_KINDS)
def test_linux_fixture_names_mime_and_count(kind, tmp_path):
    items = wl_media.fixtures(kind, str(tmp_path), RUN)
    k = SHARED["kinds"][kind]
    count = k.get("count", {}).get("linux", 1)
    assert [it["name"] for it in items] == [_templ(kind, "linux", i) for i in range(1, count + 1)]
    for it in items:
        assert it["args"][it["args"].index("--mime") + 1] == k["mime"]
        assert it["kind"] == k["console_kind"]
        if "dims" in k:
            assert it["args"][it["args"].index("--dims") + 1] == k["dims"]
        if "duration_ms" in k:
            assert it["args"][it["args"].index("--duration-ms") + 1] == str(k["duration_ms"])


def test_windows_fixture_names_mime_and_count(tmp_path):
    fx = stand_media.make_fixtures(str(tmp_path), RUN)
    for kind in LINUX_KINDS:
        k = SHARED["kinds"][kind]
        keys = ["%s%d" % (kind, i) for i in range(1, k["count"]["windows"] + 1)] if "count" in k else [kind]
        for i, key in enumerate(keys, 1):
            it = fx[key]
            assert it["name"] == _templ(kind, "windows", i)
            a = it["args"]
            assert a[a.index("--kind") + 1] == k["console_kind"]
            assert a[a.index("--mime") + 1] == k["mime"]
            assert (a[a.index("--dims") + 1] if "--dims" in a else None) == k.get("dims")
            assert (a[a.index("--duration-ms") + 1] if "--duration-ms" in a else None) == (
                str(k["duration_ms"]) if "duration_ms" in k else None)
    assert "images_multi%d" % (SHARED["kinds"]["images_multi"]["count"]["windows"] + 1) not in fx


@pytest.mark.parametrize("kind", SHARED["kinds"].keys())
def test_android_fixture_name_mime_and_console_kind(kind, tmp_path):
    k = SHARED["kinds"][kind]
    assert mf.SPEC[kind] == (k["console_kind"], k["names"]["android"].format(run="", i=1), k["mime"])
    if kind == "file_large":
        return
    items = mf.fixtures_for(kind, str(tmp_path))
    count = k.get("count", {}).get("android", 1)
    assert [it["name"] for it in items] == [k["names"]["android"].format(run="", i=i) for i in range(1, count + 1)]
    assert all(it["mime"] == k["mime"] and it["cons_kind"] == k["console_kind"] for it in items)


def test_exif_make_equal_everywhere():
    assert wl_media.MAKE == stand_media.EXIF_MAKE == mf.EXIF_MAKE == SHARED["exif_make"]


def test_app_expectations_equal_the_shared_ones():
    for platform, msg, mime in (("linux", wl_media.APP_MSGTYPE, wl_media.APP_MIME_OK),
                                ("windows", stand_media.APP_MSGTYPE, stand_media.APP_MIME_OK),
                                ("android", mf.APP_MSGTYPE, mf.APP_MIME_OK)):
        want = {k: v for k, v in SHARED["app_expect"].items() if platform in v["platforms"]}
        assert msg == {k: v["msgtype"] for k, v in want.items()}, platform
        assert mime == {k: tuple(v["mime_ok"]) for k, v in want.items()}, platform


# ---- the large file ----------------------------------------------------------------------------------------------
def _shake_sha(seed, size, chunk):
    h, left, i = hashlib.sha256(), size, 0
    while left > 0:
        b = hashlib.shake_256((seed + "%d" % i).encode()).digest(min(chunk, left))
        h.update(b)
        left -= len(b)
        i += 1
    return h.hexdigest()


def test_large_constants_equal_the_shared_ones():
    L = SHARED["large"]
    assert L["size_bytes"] == 100 * 1024 * 1024 + 1 and L["wait_s"] == 300
    for mod in (wl_media, stand_media, mf):
        assert (mod.LARGE_SIZE, mod.LARGE_CHUNK, mod.LARGE_WAIT_S) == (L["size_bytes"], L["chunk_bytes"], L["wait_s"])
    assert wl_media.CANCEL_BYTES == SHARED["cancel_bytes"]["linux"]
    assert stand_media.CANCEL_SIZE == SHARED["cancel_bytes"]["windows"]


class _Stand:
    """A stand object whose server states the upload limit `limit` (None: states none)."""
    def __init__(self, limit):
        self.cfg = {"STAND_HOMESERVER": "http://stand.invalid"}
        self.b_tok = "tok"
        self.limit = limit


@pytest.mark.parametrize("limit,want", [(52428800, 52428800), (200 * 1024 * 1024, 100 * 1024 * 1024 + 1),
                                        (None, 100 * 1024 * 1024 + 1)])
def test_large_size_rule_is_the_shared_one_on_every_platform(limit, want, monkeypatch):
    assert SHARED["large"]["size_bytes"] == 100 * 1024 * 1024 + 1
    assert wl_media.large_size(limit) == want
    assert mf.large_size(limit) == want
    monkeypatch.setattr(stand_media, "_http_get_json",
                        lambda url, token, timeout=30: {} if limit is None else {"m.upload.size": limit})
    assert stand_media.large_size(_Stand(limit)) == want


def test_large_fixture_name_and_content_follow_the_shared_values(tmp_path):
    size = 2 * 1024 * 1024 + 5
    L = SHARED["large"]
    lin = wl_media.large_fixture(str(tmp_path / "l"), RUN, size)
    assert lin["name"] == _templ("file_large", "linux")
    assert lin["sha"] == _shake_sha(L["seed_prefix"]["linux"], size, L["chunk_bytes"])
    win = stand_media.large_fixture(str(tmp_path / "w"), RUN, size)
    assert win["name"] == _templ("file_large", "windows")
    assert win["sha256"] == _shake_sha(L["seed_prefix"]["windows"], size, L["chunk_bytes"])
    assert stand_media.expected_large_sha(size) == win["sha256"]
    andr = mf.make_fixture("file_large", str(tmp_path / "a"), size=size)
    assert andr["name"] == SHARED["kinds"]["file_large"]["names"]["android"]
    assert andr["sha256"] == _shake_sha(L["seed_prefix"]["android"], size, L["chunk_bytes"])
    assert os.path.getsize(andr["path"]) == size


def test_guest_generator_uses_the_shared_seed():
    ps = stand_media.guest_gen_script("E:\\x\\f.bin", 10, 4)
    assert SHARED["large"]["seed_prefix"]["windows"] + '" + i' in ps
    assert "__SEED__" not in ps


def test_offline_and_cancel_fixture_names_follow_the_shared_values(tmp_path):
    O = SHARED["offline_names"]
    assert wl_media.offline_fixture(str(tmp_path), RUN)["name"] == O["linux"]["offline"].format(run=RUN)
    assert wl_media.cancel_fixture(str(tmp_path), RUN)["name"] == O["linux"]["cancel"].format(run=RUN)
    assert wl_media.offline_text(RUN) == O["linux"]["text"].format(run=RUN)
    assert stand_media.offline_fixture(str(tmp_path), RUN, "offline")["name"] == O["windows"]["offline"].format(run=RUN)
    cw = stand_media.offline_fixture(str(tmp_path), RUN, "cancel")
    assert cw["name"] == O["windows"]["cancel"].format(run=RUN)
    assert os.path.getsize(cw["path"]) == SHARED["cancel_bytes"]["windows"]
