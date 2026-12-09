# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""tool/scenario/l10n_core.py is the one arb reader of the Windows, Android and Linux harnesses.
Run: python3 -m pytest -q -p no:cacheprovider tool/scenario/test_l10n_core.py
"""
import glob
import json
import os
import subprocess
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
for sub in ("scenario", "windows", "android_scenario", "linux"):
    sys.path.insert(0, os.path.join(TOOL, sub))
import l10n_core as C  # noqa: E402
import l10n_needle  # noqa: E402
import scenario_lib as lib  # noqa: E402  (Android)
import uia_reader as U  # noqa: E402  (Windows)

ARBS = sorted(glob.glob(os.path.join(C.ARB_DIR, "intl_*.arb")))
SPEC_KEYS = sorted({k for spec in C.NAME_SPECS.values() for k in spec[0] if not k.startswith("literal:")})


def test_name_specs_come_from_the_json_and_are_well_formed():
    with open(C.NAME_SPECS_JSON, encoding="utf-8") as fh:
        rows = json.load(fh)["specs"]
    assert len(rows) == len(C.NAME_SPECS) == 34          # 34 entries of the table before the move
    for r in rows:
        spec = C.NAME_SPECS[(r["group"], r["key"])]
        assert spec == (tuple(r["arb_keys"]), r["mode"], r["edit_only"], r["prefer_button"], r["source"])
        assert r["mode"] in ("exact", "prefix", "dynamic"), r
    assert U.NAME_SPECS is C.NAME_SPECS


@pytest.mark.parametrize("loc", ("en", "ru"))
def test_every_spec_key_exists_in_the_locales_the_stand_runs_in(loc):
    data = C.arb(loc)
    assert [k for k in SPEC_KEYS if k not in data] == []


def test_every_spec_key_exists_in_every_arb_except_the_known_gap():
    # recentFilesBrowse is only translated into en and ru; the other locales fall back to en
    gaps = {}
    for path in ARBS:
        data = json.load(open(path, encoding="utf-8"))
        miss = [k for k in SPEC_KEYS if k not in data]
        if miss:
            gaps[os.path.basename(path)] = miss
    assert {k for v in gaps.values() for k in v} <= {"recentFilesBrowse"}, gaps


def test_names_cut_at_the_placeholder_lowercase_and_dedupe():
    assert C.names("chatViewReactWithLabel") == U.arb_names("chatViewReactWithLabel")
    assert all("{" not in n and n == n.lower() for n in C.names("chatViewReactWithLabel"))
    assert C.names("ok") == ["ok", "ок"]
    with pytest.raises(KeyError):
        C.names("noSuchKeyAnywhere")


def test_android_and_windows_read_the_same_values():
    keys = ["ok", "settings", "chatViewReactWithLabel"]
    assert lib.arb_strings(keys) == C.strings(keys)                       # Android: ru then en, raw
    assert lib.arb_strings(["ok"]) == [C.arb("ru")["ok"], C.arb("en")["ok"]]
    for k in keys:                                                        # Windows: lower, cut, en then ru
        assert U.arb_names(k) == C.names(k)
        raw = {s.split("{", 1)[0].strip().lower() for s in C.strings([k])}
        assert set(U.arb_names(k)) == raw - {""}
    import stand_media
    assert stand_media.arb_strings(["ok"]) == [C.arb("en")["ok"], C.arb("ru")["ok"]]


def test_alt_regex_is_the_escaped_alternation_android_used():
    import re
    keys = ["settings", "agentKeySave"]
    want = "|".join(re.escape(s) for s in lib.arb_strings(keys))
    assert C.alt_regex(keys) == want and want


def test_linux_cli_prints_the_needle_and_matches_the_old_command():
    cli = subprocess.run([sys.executable, os.path.join(HERE, "l10n_core.py"), "regex", "--start", "--end", "word",
                          "ok", "settings"], capture_output=True, text=True, check=True).stdout
    old = subprocess.run([sys.executable, os.path.join(TOOL, "linux", "l10n_needle.py"), "--start", "--end", "word",
                          "ok", "settings"], capture_output=True, text=True, check=True).stdout
    assert cli == old == C.needle(["ok", "settings"], start=True, end="word") == "^(ok|ок|settings|настройки)\\b"
    assert l10n_needle.needle is C.needle


def test_cli_missing_key_exits_2_naming_it():
    r = subprocess.run([sys.executable, os.path.join(HERE, "l10n_core.py"), "regex", "noSuchKey"],
                       capture_output=True, text=True)
    assert r.returncode == 2 and "noSuchKey" in r.stderr
