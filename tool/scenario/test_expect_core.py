# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""expect_core: every platform's text, wait and verdict equals the constant it replaced (pinned)."""
import os
import subprocess
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import expect_core as E  # noqa: E402


def test_pinned_texts():
    assert E.text("net_peer_text", "windows") == "offline from B"
    assert E.text("net_phone_text", "windows") == "after restore from A"
    assert E.text("net_peer_text", "android", stamp="S1") == "offline S1"
    assert E.text("net_phone_text", "android", stamp="S1") == "back S1"
    assert E.text("net_peer_text", "linux", run="R") == "after-outage-b-R"
    assert E.text("net_phone_text", "linux", run="R") == "after-outage-a-R"
    assert E.text("edit_suffix", "windows") == E.text("edit_suffix", "linux") == " v1"
    assert E.texts_list("stale_previews", "windows") == ["no messages yet", "пока нет сообщений"]


def test_pinned_waits():
    assert E.wait("net_offline_settle", "windows", 25) == 25
    assert E.wait("net_reconnect", "windows", 25) == 100
    assert E.wait("net_cut_offline", "windows") == E.wait("net_cut_offline", "windows", 25) == 50
    assert E.wait("net_offline_settle", "android") == 12
    assert E.wait("net_reconnect", "android") == 90
    assert E.wait("net_phone_after_peer_wait", "android") == 120
    assert E.wait("net_phone_after_peer_wait", "linux") == 60
    assert E.wait("net_peer_after_wait", "linux") == 60
    assert E.wait("close_bar_tree_settle", "linux") == 60


def test_sync_wait_multiple_needs_the_sync_wait():
    with pytest.raises(ValueError):
        E.wait("net_reconnect", "windows")


def test_pinned_verdicts():
    assert E.verdict("net_peer_leaked_while_cut", "windows") == \
        "A got B's message during the cut: the block does not work"
    assert E.verdict("net_peer_missing_after_restore", "windows") == \
        "A did not show B's message after the network came back"
    assert E.verdict("net_peer_leaked_while_cut", "android") == \
        "message reached the app while its network was cut"


def test_missing_platform_value_is_an_error_not_a_default():
    with pytest.raises(KeyError):
        E.text("edit_suffix", "android")


def test_dump_cli_fills_run_and_quotes():
    out = subprocess.run([sys.executable, os.path.join(HERE, "expect_core.py"), "dump", "linux", "run=R9"],
                         capture_output=True, text=True, check=True).stdout
    assert "EXP_TEXT_NET_PEER_TEXT=after-outage-b-R9" in out
    assert "EXP_TEXT_EDIT_SUFFIX=' v1'" in out
    assert "EXP_WAIT_NET_PEER_AFTER_WAIT=60" in out
    sh = subprocess.run(["bash", "-c", 'eval "$(%s %s dump linux run=R9)"; printf "%%s|" "$EXP_TEXT_NET_PHONE_TEXT" "$EXP_TEXT_EDIT_SUFFIX"'
                         % (sys.executable, os.path.join(HERE, "expect_core.py"))],
                        capture_output=True, text=True, check=True).stdout
    assert sh == "after-outage-a-R9| v1|"


HOSTILE = ["$сп-123456", "it's \"q\" (b) `id` $(id) \\ ;", "a b\tc", "x)"]


@pytest.mark.parametrize("run", HOSTILE)
def test_dump_roundtrips_hostile_run_ids_through_bash_eval(run, tmp_path):
    exp = os.path.join(HERE, "expect_core.py")
    marker = tmp_path / "ran"
    # the value must reach bash as data: nothing may execute, every value comes back exactly
    script = ('eval "$(%s %s dump linux "run=$1")" || exit 9; '
              'printf "%%s\\0%%s\\0%%s" "$EXP_TEXT_NET_PEER_TEXT" "$EXP_TEXT_NET_PHONE_TEXT" "$EXP_TEXT_EDIT_SUFFIX"'
              % (sys.executable, exp))
    r = subprocess.run(["bash", "-c", script, "x", run], capture_output=True, check=True)
    assert r.stderr == b""
    got = r.stdout.decode().split("\0")
    assert got == ["after-outage-b-" + run, "after-outage-a-" + run, " v1"]
    assert not marker.exists()
