#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""A regex for the app's own UI labels, taken from lib/l10n/intl_en.arb and intl_ru.arb.

The Linux scenario never types a UI label: it asks this helper for the label of an arb key.
  l10n_needle.py [--start] [--end word|eol|dollar] [--suffix S] [--first-sentence] [--cut STR] [--root DIR] KEY...
prints one alternation  [^](text-en-of-KEY1|text-ru-of-KEY1|...)[end][S]  of every key in both locales:
  - the text is cut at the first ICU placeholder "{" (what follows is data, not label);
    without a placeholder a trailing ellipsis / full stop is dropped (the visible hint may be shortened);
    --cut STR cuts at the first STR (before the rest of a long label, e.g. " (JPEG, PNG)");
    --first-sentence cuts at the first ". " / final "." too (long messages);
  - lower case (wl_semantics.py matches case-insensitively, the grep callers read lower-cased tree text);
  - escaped with POSIX-ERE-safe backslashes only (no "\\ " for a space), groups are plain "(...)" so the same
    string works in Python re (wl_semantics.py) and in grep -E;
  - --start anchors at the start; --end word adds \\b, eol adds (\\n|$), dollar adds $; --suffix is appended
    verbatim after the group (a regex of the caller's, e.g. the data that follows the label).
A key missing from an arb file, or one whose text is empty after the cut, exits 2 naming the key: an empty
needle would match everything.
"""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "scenario"))
import l10n_core  # noqa: E402  (the one arb reader; this file is the old command name)
from l10n_core import LOCALES, die, label, needle, root_default, texts  # noqa: E402,F401


def main(argv):
    return l10n_core.main(argv, __doc__)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
