#!/usr/bin/env python3
"""Falsification of check_unencrypted_banner_guard.py: passes on a clean copy,
fails on every place the banner stands once its condition is spoiled, and on a
spoiled example of every form a condition can take."""
import importlib.util, pathlib, re, shutil, subprocess, sys, tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
GUARD = ROOT / "scripts/check_unencrypted_banner_guard.py"
UI = "lib/barechat/ui/"

spec = importlib.util.spec_from_file_location("guard", GUARD)
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)


def run(root):
    return subprocess.run([sys.executable, "-I", "-B", str(GUARD), str(root)], capture_output=True, text=True).returncode


def tree(view):
    """The exit code of the guard over a copy whose chat_view.dart is `view`."""
    with tempfile.TemporaryDirectory() as t:
        d = pathlib.Path(t) / UI
        d.mkdir(parents=True)
        shutil.copy(ROOT / UI / "chat_controller.dart", d / "chat_controller.dart")
        (d / "chat_view.dart").write_text(view)
        return run(pathlib.Path(t))


GOOD = "c.isConfirmedUnencrypted && !_unencryptedBannerDismissed"
TEXT = "Text(l10n.chatViewUnencryptedBannerText)"
# every form the condition can take; {c} is where the condition stands
FORMS = {
    "if element": "build() {{ return Column(children: [ if ({c}) %s, Other() ]); }}" % TEXT,
    "if block": "build() {{ if ({c}) {{ list.add(%s); }} }}" % TEXT,
    "ternary": "build() {{ return Column(children: [ {c} ? Semantics(child: %s) : const SizedBox() ]); }}" % TEXT,
    "named argument": "build() {{ return Box(child: {c}\n ? %s\n : null); }}" % TEXT,
    "variable": "build() {{ final show = {c}; return Column(children: [ if (show) %s ]); }}" % TEXT,
    "getter": "bool get _show => {c};\nbuild() {{ return _show ? %s : none; }}" % TEXT,
    "widget in a variable": "build() {{ final Widget? banner = {c} ? %s : null; }}" % TEXT,
}
SPOILED = {
    "bare isEncrypted": "!c.isEncrypted && !_unencryptedBannerDismissed",
    "no plain room": "!_unencryptedBannerDismissed",
    "no dismissal": "c.isConfirmedUnencrypted",
    "either will do": "c.isConfirmedUnencrypted || !_unencryptedBannerDismissed",
    "negated": "!(c.isConfirmedUnencrypted && !_unencryptedBannerDismissed)",
}
# forms that must fail whatever the condition says
UNPROVEN = {
    "else branch": "build() {{ return {c} ? none : %s; }}" % TEXT,
    "else element": "build() {{ return Column(children: [ if ({c}) none else %s ]); }}" % TEXT,
    "helper of its own": "Widget _banner() => %s;\nbuild() {{ if ({c}) {{ x(_banner()); }} }}" % TEXT,
    "a sibling's if": "build() {{ return Column(children: [ if ({c}) A(), %s ]); }}" % TEXT,
    "an earlier block": "build() {{ if ({c}) {{ a(); }}\n list.add(%s); }}" % TEXT,
    "condition elsewhere": "build() {{ return Column(children: [ if (c.showBanner) %s ]); }}" % TEXT,
    "drawn nowhere": "build() {{ return none; }}",
}


def main():
    real = (ROOT / UI / "chat_view.dart").read_text()
    assert tree(real) == 0, "clean copy must pass"

    # Every place the banner stands, spoiled one condition at a time.
    sites = list(guard.banner_sites(guard.blank(real)))
    assert sites, "the banner is gone from chat_view.dart"
    spoiled = 0
    for a, b in sorted({span for _, spans in sites for span in spans}):
        for word, instead in (("c.isConfirmedUnencrypted", "!c.isEncrypted"),
                              ("!_unencryptedBannerDismissed", "true")):
            if word in real[a:b]:
                spoiled += 1
                assert tree(real[:a] + real[a:b].replace(word, instead) + real[b:]) == 1, \
                    f"spoiled {word} at offset {a} must fail"
    assert spoiled >= 2, "no condition of the banner was spoiled"

    for name, form in FORMS.items():
        assert tree(form.format(c=GOOD)) == 0, f"{name}: a sound condition must pass"
        for how, cond in SPOILED.items():
            assert tree(form.format(c=cond)) == 1, f"{name}: {how} must fail"
    for name, form in UNPROVEN.items():
        assert tree(form.format(c=GOOD)) == 1, f"{name}: must fail"

    with tempfile.TemporaryDirectory() as t:
        d = pathlib.Path(t) / UI
        d.mkdir(parents=True)
        for f in ("chat_view.dart", "chat_controller.dart"):
            shutil.copy(ROOT / UI / f, d / f)
        c = d / "chat_controller.dart"
        old = "=> encryption == RoomEncryption.plain"
        assert old in c.read_text(), "mutation anchor is gone from chat_controller.dart"
        c.write_text(c.read_text().replace(old, "=> !isEncrypted"))
        assert run(pathlib.Path(t)) == 1, "unknown read as plain must fail"
    print("guard falsification: ok")


main()
