# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_PROVENANCE_NO_DEFAULT_APK
# purpose: The provenance step compares the installed APK only with the file or hash the
#   caller names (APK_PATH / APK_SHA256); a release APK lying under build/ in the working
#   directory is never picked up as the expected one.
# input: none (device, install and Runner are stubbed; no device, no network).
# output: pytest result.
# sideEffects: writes files under a temporary directory.
# END_TEST_PROVENANCE_NO_DEFAULT_APK

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import scenario as scn  # noqa: E402
import scenario_lib as lib  # noqa: E402


class FakeDev:
    def __init__(self, *a, **k):
        self.mode = None

    def adb(self, *a, **k):
        return "versionName=1.0 versionCode=1"


class FakeRunner:
    last = None

    def __init__(self, dev, env):
        self.rows, self.notes, self.latency = [], [], []
        FakeRunner.last = self

    def record(self, name, ok, files, reason):
        self.rows.append((name, ok, files, reason))

    def run(self):
        pass

    def peer_logout(self):
        pass


def drive(monkeypatch, tmp_path, apk_env=None):
    work = tmp_path / "work"
    work.mkdir()
    art = tmp_path / "build/app/outputs/flutter-apk"
    art.mkdir(parents=True)
    (art / "app-x86_64-release.apk").write_bytes(b"some other build")
    monkeypatch.chdir(tmp_path)
    for k, v in {"STAND_HOMESERVER": "http://x", "STAND_ACCOUNTS_FILE": str(tmp_path / "a.env"),
                 "BC_CONSOLE_BIN": "x", "ANDROID_SERIAL": "s",
                 "SCENARIO_PHONE": "p", "SCENARIO_PEER": "q", "SCENARIO_THIRD": "r"}.items():
        monkeypatch.setenv(k, v)
    for k in ("APK_PATH", "APK_SHA256", "SCENARIO_MODE"):
        monkeypatch.delenv(k, raising=False)
    for k, v in (apk_env or {}).items():
        monkeypatch.setenv(k, v)
    monkeypatch.setattr(scn, "Device", FakeDev)
    monkeypatch.setattr(scn, "install", lambda dev: "a" * 64)
    monkeypatch.setattr(scn, "Runner", FakeRunner)
    monkeypatch.setattr(scn, "prepare_accounts", lambda rid, env: (3, []))
    monkeypatch.setattr(lib, "mode_from_package_dump", lambda t: "release")
    monkeypatch.setattr(lib, "commit_run", lambda parent, w, mode, stamp=None: "stub")
    monkeypatch.setattr(lib, "discard_run", lambda w: None)
    monkeypatch.setattr(sys, "argv", ["scenario.py"])
    scn.run_main(str(tmp_path), str(work))
    return {r[0]: r for r in FakeRunner.last.rows}


def test_build_dir_apk_is_not_an_expected_hash(monkeypatch, tmp_path):
    rows = drive(monkeypatch, tmp_path)
    ok, why = rows["build_provenance"][1], rows["build_provenance"][3]
    assert ok, why
    assert "no expected sha to compare" in why


def test_named_apk_hash_still_decides(monkeypatch, tmp_path):
    rows = drive(monkeypatch, tmp_path, {"APK_SHA256": "b" * 64})
    assert not rows["build_provenance"][1]
    assert "mismatch" in rows["build_provenance"][3]
