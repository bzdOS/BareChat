#!/usr/bin/env python3
"""Falsification of check_unencrypted_banner_guard.py: passes on a clean copy,
fails on each of two seeded defects."""
import pathlib, shutil, subprocess, sys, tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
GUARD = ROOT / "scripts/check_unencrypted_banner_guard.py"
UI = "lib/barechat/ui/"


def run(root):
    return subprocess.run([sys.executable, "-I", str(GUARD), str(root)], capture_output=True, text=True).returncode


def copy(tmp):
    d = pathlib.Path(tmp) / UI
    d.mkdir(parents=True)
    for f in ("chat_view.dart", "chat_controller.dart"):
        shutil.copy(ROOT / UI / f, d / f)
    return pathlib.Path(tmp)


def main():
    with tempfile.TemporaryDirectory() as t:
        assert run(copy(t)) == 0, "clean copy must pass"
    with tempfile.TemporaryDirectory() as t:
        r = copy(t)
        v = r / UI / "chat_view.dart"
        v.write_text(v.read_text().replace("c.isConfirmedUnencrypted && !_unencryptedBannerDismissed", "!c.isEncrypted && !_unencryptedBannerDismissed"))
        assert run(r) == 1, "banner from !isEncrypted must fail"
    with tempfile.TemporaryDirectory() as t:
        r = copy(t)
        c = r / UI / "chat_controller.dart"
        c.write_text(c.read_text().replace("=> encryption == RoomEncryption.plain", "=> !isEncrypted"))
        assert run(r) == 1, "unknown read as plain must fail"
    print("guard falsification: ok")


main()
