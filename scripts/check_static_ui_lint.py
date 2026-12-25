#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Gate static UI/UX defects (tool/static_ui_lint.dart) against a dated baseline.

Why this exists
----------------
A single UI-review pass on 2026-08-26 found, all shipping in main
simultaneously: hardcoded English strings sitting next to 2304 ARB-driven
translations (`lib/barechat/ui/chat_list.dart:2094` — `'Chats are encrypted
end-to-end'` — and its neighbouring `Tooltip(message: 'Your messages are
protected with end-to-end encryption')`); icon buttons and InkWells with no
Tooltip, no Semantics label, and no text child anywhere reachable from them
(`lib/barechat/features/whats_new.dart` had exactly this); and a Tooltip
whose message just restates the label it sits on
(`message_bubble.dart:1932`, `:2319`, `:4642`). None of that shows up in
`flutter analyze` or `dart analyze`, because none of it is a compile-time or
even a lint-time defect — it is a UX regression that only a widget-tree-aware
pass can see. `tool/static_ui_lint.dart` is that pass: a real
package:analyzer AST walk (see its own file header for why a regex over
Dart source was rejected outright, and for the concrete detection rule and
exclusions of each class below).

Why a baseline gate, not a zero gate
-------------------------------------
The codebase already had every one of these classes present, in real
numbers (see BASELINE below), before this checker existed. Setting the
threshold to zero would make CI red on the day this script lands, for
defects nobody has agreed to fix yet, on a codebase this project's own
history (wave-by-wave remediation of the requirements in requirements/map/) treats as
mid-remediation, not broken. A baseline that can only go DOWN keeps CI green
today, still catches every *new* regression the moment it lands, and turns
existing debt into a visible, dated number instead of an invisible one.

The baseline below is NOT an approval of these counts. It is a debt record:
"this many of this defect class existed in main on this date, tracked, and
not silently allowed to grow." Lowering it as violations get fixed is
expected and welcome; raising it requires a real, reviewed reason (a new,
deliberately unfixed instance — document why in the commit, the way
scripts/check_backend_reachability.py's ALLOWED dict requires a concrete
reason for every entry).

What is and is not gated
--------------------------
Every class tool/static_ui_lint.dart reports is gated here EXCEPT
`hardcoded_style_total_hits`: that one is reported as a per-file outlier
list, explicitly to guide cleanup, not to be summed into one number that a
single new `Color(0xFF...)` anywhere would trip — the file count
(`hardcoded_style_files`) is what's gated instead, matching the tool's own
framing of that class as "find the outlier FILES."

Usage: python3 scripts/check_static_ui_lint.py
Exit 0 = every gated count is at or below its baseline.
Exit 1 = at least one count regressed, or the checker itself is broken.
"""
import json
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOOL = os.path.join(ROOT, 'tool/static_ui_lint.dart')

# Recorded 2026-08-27, from a run of tool/static_ui_lint.dart over lib/ on
# main (136 files scanned, 0 parse failures). A debt record, not an
# approval — see the module docstring. Each count may only go DOWN without
# a documented reason.
#
# Lowered 2026-08-28 after a localisation pass over login.dart, chat_list.dart,
# and chat_list_item.dart (the screens a new user cannot avoid), plus the
# unlabeled_tappable/restating_tooltip fixes in chat_view.dart/message_bubble.dart
# — real measured values from tool/static_ui_lint.dart after that work, not an
# adjustment to accommodate work not done. hardcoded_string went 427->309;
# restating_tooltip 4->0; unlabeled_tappable 3->1 (the remaining one,
# message_bubble.dart's `_AvatarFocusRing`, is a documented false positive —
# its sole call site already wraps it in an external Semantics+Tooltip the
# tool's per-method AST walk can't see across the widget-class boundary).
#
# Lowered again 2026-08-28 after a full localisation pass over
# message_bubble.dart (the last screen file this project's l10n audits had
# deliberately left for its own session) — real measured value from
# tool/static_ui_lint.dart after that work: hardcoded_string went 309->77
# (all 232 of message_bubble.dart's own hardcoded_string findings converted
# to `l10n?.key ?? 'English fallback'`, matching that file's established
# nullable-L10n pattern; the remaining 77 are in other files, out of this
# session's scope).
#
# hardcoded_style_files 37->31: the message bubble's parts take paddings,
# sizes and colours from the design tokens.
BASELINE = {
    'hardcoded_string': 77,
    'unlabeled_tappable': 0,
    'restating_tooltip': 0,
    'caption_cluster': 0,
    'hardcoded_style_files': 31,
}


def main() -> int:
    if not os.path.isfile(TOOL):
        print(f'check_static_ui_lint: {os.path.relpath(TOOL, ROOT)} is '
              'missing — the checker this script gates does not exist. '
              'Failing loudly rather than reporting a vacuous pass.')
        return 1

    try:
        proc = subprocess.run(
            ['dart', 'run', TOOL, '--json'],
            cwd=ROOT, capture_output=True, text=True, timeout=300)
    except (OSError, subprocess.TimeoutExpired) as err:
        print(f'check_static_ui_lint: failed to run dart: {err}')
        return 1

    if proc.returncode != 0:
        print('check_static_ui_lint: tool/static_ui_lint.dart exited '
              f'{proc.returncode}, not 0:')
        print(proc.stdout[-4000:])
        print(proc.stderr[-4000:])
        return 1

    try:
        data = json.loads(proc.stdout)
        summary = data['summary']
    except (json.JSONDecodeError, KeyError, TypeError) as err:
        print('check_static_ui_lint: could not parse the tool\'s --json '
              f'output ({err}). Failing loudly rather than reporting a '
              'vacuous pass — the tool\'s output shape has probably '
              'changed and this script needs updating to match.')
        print(proc.stdout[-4000:])
        return 1

    if summary.get('parse_failures', 0) > 0:
        print(f"check_static_ui_lint: {summary['parse_failures']} file(s) "
              "failed to parse. That can silently hide real findings in "
              "those files — treat this run as untrusted and fix the "
              "parse failure(s) first.")
        return 1

    problems = []
    for key, baseline in BASELINE.items():
        actual = summary.get(key)
        if actual is None:
            problems.append(f'{key}: missing from tool output entirely — '
                             'the tool\'s summary shape has changed.')
            continue
        if actual > baseline:
            problems.append(
                f'{key}: {actual} > baseline {baseline} '
                f'(+{actual - baseline}). Run `dart run '
                f'{os.path.relpath(TOOL, ROOT)}` to see the new finding(s), '
                'fix them, or — if this is a deliberate, reviewed new '
                'instance — raise BASELINE here with a concrete reason.')

    files_scanned = summary.get('files_scanned', 0)
    if files_scanned < 50:
        # This project's lib/ has 130+ Dart files as of this writing; a
        # much smaller count means the tool was run from the wrong
        # directory or lib/ is missing content, not that the codebase
        # shrank. A vacuous pass on an empty scan is worse than useless.
        problems.append(
            f'only {files_scanned} files scanned — expected 100+. Run '
            'from the repo root; refusing to treat a near-empty scan as a '
            'pass.')

    if problems:
        print('check_static_ui_lint: static UI/UX defects regressed past '
              'the recorded baseline.')
        for p in problems:
            print(f'  {p}')
        return 1

    print('check_static_ui_lint: OK — ' +
          ', '.join(f'{k}={summary.get(k)}' for k in BASELINE) +
          f' (files_scanned={files_scanned}), all at or below baseline.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
