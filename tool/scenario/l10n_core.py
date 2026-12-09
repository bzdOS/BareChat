#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""The one reader of the app's arb files for the three stand harnesses (lib/l10n/intl_<locale>.arb).

  Windows  uia_reader.arb_names / NAME_SPECS  -> names(key), NAME_SPECS (tool/scenario/name_specs.json)
  Android  scenario_lib.arb_strings, agent_steps._alt -> strings(keys), alt_regex(keys)
  Linux    tool/linux/l10n_needle.py, l10n_re.sh -> needle(...), CLI:
             python3 tool/scenario/l10n_core.py regex [--start] [--end word|eol|dollar] [--suffix S]
                     [--first-sentence] [--cut STR] [--root DIR] KEY...
           (l10n_needle.py is the same command, kept for its callers)

Each form keeps the exact output its platform had before the move; the three differ on purpose (case, cutting at
"{", locale order) and a test pins every one (tool/scenario/test_l10n_core.py). An arb file is read once per process.
"""
import argparse
import functools
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
ARB_DIR = os.path.join(ROOT, "lib", "l10n")
NAME_SPECS_JSON = os.path.join(HERE, "name_specs.json")


@functools.lru_cache(maxsize=None)
def _load(path):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def arb(locale, root=None):
    """The parsed intl_<locale>.arb (cached by path)."""
    base = os.path.join(root, "lib", "l10n") if root else ARB_DIR
    return _load(os.path.join(base, "intl_%s.arb" % locale))


# -- Windows: accessible names ------------------------------------------------------------------
NAME_LOCALES = ("en", "ru")


def names(key, locales=NAME_LOCALES):
    """Lower-case accessible names of one key per locale, deduplicated. A placeholder string is cut at its first
    "{": what the app builds is "<prefix><argument>", so the prefix is what is matched. KeyError on a missing key."""
    out = []
    for loc in locales:
        name = arb(loc)[key].split("{", 1)[0].strip().lower()
        if name and name not in out:
            out.append(name)
    return out


def _load_specs():
    """NAME_SPECS: (group, key) -> (arb keys, mode, edit nodes only, prefer buttons, source), from name_specs.json."""
    data = _load(NAME_SPECS_JSON)
    return {(r["group"], r["key"]): (tuple(r["arb_keys"]), r["mode"], r["edit_only"], r["prefer_button"], r["source"])
            for r in data["specs"]}


NAME_SPECS = _load_specs()


# -- Android: raw strings and an alternation ----------------------------------------------------
ANDROID_LOCALES = ("ru", "en")


def strings(keys, root=None, locales=ANDROID_LOCALES):
    """The raw text of each key in each locale, locale-major (all keys of ru, then of en)."""
    out = []
    for loc in locales:
        data = arb(loc, root)
        out += [data[k] for k in keys]
    return out


def alt_regex(keys, root=None, locales=ANDROID_LOCALES):
    """re.escape of every string of strings(keys) joined by |."""
    return "|".join(re.escape(s) for s in strings(keys, root, locales))


# -- Linux: an ERE/Python needle ----------------------------------------------------------------
LOCALES = ("en", "ru")
_SPECIAL = re.compile(r"([\\.^$*+?()\[\]{}|])")


def die(msg):
    sys.stderr.write("l10n_needle: %s\n" % msg)
    raise SystemExit(2)


def root_default():
    return ROOT


def label(text, first_sentence=False, cut=""):
    """The fixed leading text of an arb message: cut at --cut, at the first ICU placeholder "{"; without one a
    trailing ellipsis / full stop is dropped, and with first_sentence the text stops at its first sentence end."""
    if cut and cut in text:
        text = text.split(cut, 1)[0]
    if "{" in text:
        return text.split("{", 1)[0]
    if first_sentence:
        text = re.split(r"[.!?…](?:\s|$)", text, 1)[0]
    return re.sub(r"(?:…|\.{1,3})\s*$", "", text)


def texts(keys, root=None, first_sentence=False, cut=""):
    """Lower-cased label per key and locale; exit 2 naming the key if one is missing or empty."""
    root = root or root_default()
    out = []
    arbs = {}
    for loc in LOCALES:
        path = os.path.join(root, "lib", "l10n", "intl_%s.arb" % loc)
        with open(path, encoding="utf-8") as fh:
            arbs[loc] = json.load(fh)
    for key in keys:
        for loc in LOCALES:
            raw = arbs[loc].get(key)
            if not isinstance(raw, str):
                die("key %r is not in intl_%s.arb" % (key, loc))
            t = label(raw, first_sentence, cut).lower()
            if not t.strip():
                die("key %r has no fixed text before its placeholder in intl_%s.arb" % (key, loc))
            if t not in out:
                out.append(t)
    return out


def needle(keys, root=None, start=False, end="", suffix="", first_sentence=False, cut=""):
    alts = "|".join(_SPECIAL.sub(r"\\\1", t) for t in texts(keys, root, first_sentence, cut))
    tail = {"": "", "word": r"\b", "eol": r"(\n|$)", "dollar": "$"}[end]
    return "%s(%s)%s%s" % ("^" if start else "", alts, tail, suffix)


def main(argv, doc=__doc__):
    """CLI: `regex KEY...` (the first argument "regex" is optional, as l10n_needle.py never had it)."""
    if argv and argv[0] == "regex":
        argv = argv[1:]
    ap = argparse.ArgumentParser(description=doc.split("\n")[0])
    ap.add_argument("--start", action="store_true")
    ap.add_argument("--end", choices=("word", "eol", "dollar"), default="")
    ap.add_argument("--suffix", default="")
    ap.add_argument("--first-sentence", action="store_true")
    ap.add_argument("--cut", default="", help="cut the text at the first occurrence of this string (a trailing hint such as \" (\")")
    ap.add_argument("--root")
    ap.add_argument("keys", nargs="+")
    a = ap.parse_args(argv)
    sys.stdout.write(needle(a.keys, a.root, a.start, a.end, a.suffix, a.first_sentence, a.cut))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
