#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Behaviour tests of l10n_needle.py on the REAL arb files, and of the scenario's needle functions built on it."""
import io
import os
import re
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import wl_semantics as sem  # noqa: E402

HELPER = os.path.join(HERE, "l10n_needle.py")


def cli(*args):
    return subprocess.run([sys.executable, HELPER] + list(args), capture_output=True, text=True)


def needle(*args):
    r = cli(*args)
    assert r.returncode == 0, r.stderr
    return r.stdout


def bash(script):
    r = subprocess.run(["bash", "-c", script], capture_output=True, text=True, cwd=HERE)
    return r.returncode, r.stdout, r.stderr


def fn_out(name, *args):
    """Run a needle function of wl_scenario.sh (its one-line definition plus l10n_re.sh) and return its output."""
    script = ('. ./l10n_re.sh; eval "$(sed -n \'/^%s() /,/^}/p\' wl_scenario.sh | sed \'/^# /d\')"; %s %s'
              % (name, name, " ".join("'%s'" % a for a in args)))
    rc, out, err = bash(script)
    assert rc == 0, (name, err)
    return out


class Helper(unittest.TestCase):
    def test_room_id_matches_both_locales_not_a_room_name(self):
        n = needle("--start", "roomSettingsRoomIdLabel")
        self.assertEqual(n, "^(room id: |id комнаты: )")
        for good in ("ID комнаты: !abc:localhost", "Room ID: !abc:localhost"):
            self.assertTrue(re.search(n, good, re.I), good)
        self.assertFalse(re.search(n, "Комната", re.I))
        self.assertFalse(re.search(n, "scn-room", re.I))

    def test_accept(self):
        n = needle("--start", "--end", "word", "accept")
        for good in ("Принять", "Accept", "accept\nsome description"):
            self.assertTrue(re.search(n, good, re.I), good)
        self.assertFalse(re.search(n, "Accepted rooms", re.I))
        self.assertFalse(re.search(n, "Принятые", re.I))

    def test_grep_e_accepts_the_same_string(self):
        n = needle("--start", "roomSettingsRoomIdLabel")
        for text, rc in (("id комнаты: !x:y\n", 0), ("room id: !x:y\n", 0), ("комната\n", 1)):
            r = subprocess.run(["grep", "-Eq", n], input=text, text=True)
            self.assertEqual(r.returncode, rc, text)

    def test_missing_key_fails_loudly_naming_it(self):
        r = cli("--start", "noSuchKeyInTheArb")
        self.assertEqual(r.returncode, 2)
        self.assertIn("noSuchKeyInTheArb", r.stderr)
        self.assertEqual(r.stdout, "")

    def test_placeholder_only_text_fails_not_empty_needle(self):
        d = os.path.join(os.environ.get("TMPDIR", "/tmp"), "l10n_needle_t_%d" % os.getpid())
        os.makedirs(os.path.join(d, "lib", "l10n"), exist_ok=True)
        for loc in ("en", "ru"):
            with open(os.path.join(d, "lib", "l10n", "intl_%s.arb" % loc), "w", encoding="utf-8") as f:
                f.write('{"onlyPlaceholder": "{count} things"}')
        try:
            r = cli("--root", d, "onlyPlaceholder")
            self.assertEqual(r.returncode, 2)
            self.assertIn("onlyPlaceholder", r.stderr)
        finally:
            for loc in ("en", "ru"):
                os.remove(os.path.join(d, "lib", "l10n", "intl_%s.arb" % loc))
            os.removedirs(os.path.join(d, "lib", "l10n"))

    def test_cut_suffix_and_sentence(self):
        self.assertEqual(needle("--first-sentence", "agentErrorBadKey"), "(the api key was rejected|api-ключ отклонён)")
        n = needle("--suffix", r"404\)", "agentErrorHttp")
        self.assertTrue(re.search(n, "the service returned an error (http 404)", re.I))
        self.assertFalse(re.search(n, "the service returned an error (http 500)", re.I))
        self.assertTrue(re.search(needle("--start", "--cut", " (", "importPhotosTooltip"), "Make stickers from your photos (JPEG, PNG)", re.I))


class Scenario(unittest.TestCase):
    def test_every_needle_function_builds_from_the_arb_files(self):
        """No needle/regex function of wl_scenario.sh or wl_gates*.sh falls back to the failure marker."""
        script = r'''
. ./l10n_re.sh
here="$PWD"   # the scripts' own directory, as wl_scenario.sh sets it before any function runs
for src in wl_scenario.sh wl_gates.sh wl_gates_lib.sh; do
  for f in $(grep -o '^[a-z_]*\(_needle\|_re\)()' $src | tr -d '()'); do
    eval "$(sed -n "/^$f() /,/^}/p" $src | sed '/^# /d')"
    case $f in sticker_tile_needle|agent_err_http_needle|chip_model_needle|g_room_re) out="$($f x.png 2>&1)" ;; *) out="$($f 2>&1)" ;; esac
    case "$out" in *L10N-NEEDLE-FAILED*|*l10n_needle:*) echo "BAD $f: $out" ;; esac
  done
done
echo DONE
'''
        rc, out, err = bash(script)
        self.assertIn("DONE", out)
        self.assertNotIn("BAD", out, out)

    def test_open_a_dialog_line_is_recognised_in_russian_and_english(self):
        n = fn_out("room_id_needle")
        for line in ("ID комнаты: !x:y", "Room ID: !x:y"):
            nodes = [{"role": "panel", "name": "Приглашение", "description": "", "x": 1, "y": 1, "w": 9, "h": 9},
                     {"role": "label", "name": line, "description": "", "x": 1, "y": 1, "w": 9, "h": 9}]
            out = io.StringIO()
            rc = sem.main(["has", "--regex", n], reader=lambda pid, **kw: nodes, out=out)
            self.assertEqual(rc, 0, line)
        nodes = [{"role": "panel", "name": "Приглашение", "description": "", "x": 1, "y": 1, "w": 9, "h": 9}]
        self.assertEqual(sem.main(["has", "--regex", n], reader=lambda pid, **kw: nodes, out=io.StringIO()), 1)

    def test_accept_needle_function(self):
        n = fn_out("accept_needle")
        for good in ("Принять", "Accept"):
            self.assertTrue(re.search(n, good, re.I), good)
        self.assertFalse(re.search(n, "Комната", re.I))

    def test_chat_open_oracle_is_not_met_by_the_chat_list(self):
        """chat_re ("chat opened" in join_a and the gates) is met by the chat screen's composer only. The tree of the
        list right after a join (names as read on 08.12, Linux run 184348) has a row whose subtitle is the member
        count; that count made join_a take the list for an opened chat."""
        script = ('. ./l10n_re.sh; eval "$(sed -n \'/^composer_needle() /,/^}/p\' wl_scenario.sh | sed \'/^# /d\')"; '
                  'eval "$(grep -m1 \'^chat_re=\' wl_scenario.sh)"; printf %s "$chat_re"')
        rc, n, err = bash(script)
        self.assertEqual(rc, 0, err)
        self.assertTrue(n)

        def tree(*names):
            return [{"role": "label", "name": x, "description": "", "x": 1, "y": 1, "w": 9, "h": 9} for x in names]

        def has(nodes):
            return sem.main(["has", "--regex", n], reader=lambda pid, **kw: nodes, out=io.StringIO())

        chat_list = ["barechat", "чаты (2)", "поиск чатов поиск комнат…", "1 комната соответствует «scn-184348»",
                     "scn-184348", "18:44"]
        for count in ("1 участник", "2 участника", "1 participant", "2 participants"):
            self.assertEqual(has(tree(*chat_list, count)), 1, count)
        for hint in ("Сообщение...", "Message..."):
            self.assertEqual(has(tree(*chat_list, "scn-184348", "0 сообщ. · 1 участник", hint)), 0, hint)

    def test_login_form_and_chat_markers(self):
        n = fn_out("login_form_re")
        self.assertTrue(re.search(n, "вход в barechat имя пользователя", re.I))
        self.assertTrue(re.search(n, "BareChat Login", re.I))



class CacheTest(unittest.TestCase):
    """l10n_re builds a needle once per argument list: the scenario's wait loops ask for the same needles on every poll."""

    def run_counted(self, calls, cache, helper_body="print('(x|y)')"):
        import tempfile
        d = tempfile.mkdtemp()
        stub, log = os.path.join(d, "stub.py"), os.path.join(d, "calls")
        with open(stub, "w") as f:
            f.write("import sys\nopen(%r, 'a').write('1\\n')\n%s\n" % (log, helper_body))
        script = "L10N_NEEDLE_PY=%s L10N_CACHE_DIR=%s; . ./l10n_re.sh; %s" % (stub, cache, "; ".join(calls))
        rc, out, err = bash(script)
        n = len(open(log).read().splitlines()) if os.path.exists(log) else 0
        return out, n

    def test_second_call_reads_the_cache(self):
        import tempfile
        cache = os.path.join(tempfile.mkdtemp(), "c")
        out, n = self.run_counted(["l10n_re a; echo", "l10n_re a; echo", "x=$(l10n_re a); echo $x"], cache)
        self.assertEqual(out.split(), ["(x|y)"] * 3)
        self.assertEqual(n, 1)

    def test_other_arguments_build_again(self):
        import tempfile
        cache = os.path.join(tempfile.mkdtemp(), "c")
        _, n = self.run_counted(["l10n_re a", "l10n_re --start a", "l10n_re a b"], cache)
        self.assertEqual(n, 3)

    def test_failure_is_not_cached(self):
        import tempfile
        cache = os.path.join(tempfile.mkdtemp(), "c")
        out, n = self.run_counted(["l10n_re k; echo", "l10n_re k; echo"], cache, "sys.exit(2)")
        self.assertEqual(out.split(), ["L10N-NEEDLE-FAILED:k"] * 2)
        self.assertEqual(n, 2)

    def test_cache_dir_follows_the_arb_content(self):
        rc, out, _ = bash("unset L10N_CACHE_DIR; . ./l10n_re.sh; echo $L10N_CACHE_DIR")
        self.assertEqual(rc, 0)
        import hashlib
        root = os.path.dirname(os.path.dirname(HERE))
        h = hashlib.sha1()
        for p in (os.path.join(root, "lib", "l10n", "intl_en.arb"), os.path.join(root, "lib", "l10n", "intl_ru.arb"), HELPER,
                  os.path.join(root, "tool", "scenario", "l10n_core.py")):   # the logic moved there
            h.update(open(p, "rb").read())
        self.assertTrue(out.strip().endswith("-" + h.hexdigest()[:16]), out)


if __name__ == "__main__":
    unittest.main()
