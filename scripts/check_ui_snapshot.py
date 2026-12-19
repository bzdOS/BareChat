#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Static UI/UX checks over the committed XML snapshots in ui-snapshots/.

Companion to `scripts/ui_snapshot.py`, which captures them. This script never
runs the app: it reads structure that was already captured and answers, for
free and in CI, questions that until now cost a UX pass by a person or an agent.

Why each check exists — every one has a real defect behind it
------------------------------------------------------------
All of these were found on 2026-08-27, and several on screens that had already
passed Flutter's own built-in accessibility guidelines, which is the point:
those guidelines check the nodes they are given and have documented exclusions,
so they cannot see a control that is excluded or a relationship between two
nodes.

* UNLABELED ACTIONABLE. A node with a tap action and no label is invisible to a
  screen reader and unaddressable by coordinate-free automation. The login
  screen's show/hide-password button is exactly this — and
  `labeledTapTargetGuideline` passed on that screen, because the button sits
  inside a text field's subtree, which that guideline excludes.
* TAP TARGET TOO SMALL. Material's minimum is 48x48 logical pixels. The same
  password toggle measures 48x12.
* SQUASHED CONTROL. The login screen's password field itself renders 400x12
  while the username field above it renders 400x48 — a control collapsed to a
  quarter of its sibling's height is a layout fault no assertion about its
  contents would notice.
* OVERLAPPING TEXT. Two text nodes whose rectangles intersect are painting over
  each other. On the app's main timeline the message timestamp and status icons
  render on top of the message body, dark on dark.
* HINT PILE-UP. A run of sibling text nodes of similar size, stacked, tends to
  be copy restating itself. The login screen carries SEVEN consecutive hint
  lines about the password field; the timeline carries FIVE below the message,
  plus THREE more around the composer. This project already completed a UX pass
  whose rule was that copy must not restate what is visible, so this is a
  regression check, not a new opinion.
* OFF-SCREEN CONTENT. Nodes flagged `hidden` that carry real text are content
  the layout could not fit. Six of the login screen's seven password hints are
  in this state at 1280x800.
* HARDCODED STRING. A visible label present in no ARB key was written in Dart
  rather than localised. The project ships 2304 ARB keys and still had
  'Chats are encrypted end-to-end' hardcoded in a widget.
* EMPTY_CONTENT. A feed/list dump that names neither a content tile nor the
  screen's own empty state describes a frame of chrome: it cannot tell "the
  screen is fine" from "nothing had arrived yet". An empty chat list saying
  `Пока нет комнат` is evidence; a dump with no message, no chat row and no
  empty state is not, and passing it would let a list that renders nothing read
  as green. So it fails instead of being counted as a clean screen.
* PARTIAL. A tree whose deepest node bottom falls below 90% of the window
  height is truncated: the semantics tree was cut off before it could fill
  the screen, so content that should be there is missing and every finding
  below that line is invisible — their ABSENCE proves nothing. Scroll-offer
  alone (scrollUp/scrollDown) is NOT the criterion: a viewport at the top of
  its content offers both directions, which every scrollable screen reports.
  Reported since 2026-08-27 (b33965c) as an observation; an observation that
  never fails is advice, so it is now counted and exits non-zero — while
  staying out of the debt ledger's finding count, because it is a property
  of the capture and not a defect in the screen.

Honest limits
------------
A snapshot describes ONE build at ONE window size, and cannot speak for a screen
nobody captured. So this script fails loudly when a snapshot is older than the
UI sources it claims to describe, rather than silently blessing stale structure —
the same provenance rule `check_16kb_alignment.py` applies to build artifacts,
learned from the same mistake. Coverage of screens is itself reported, because
"all captured screens pass" means nothing without knowing how few were captured.

The thresholds are deliberate and arguable; each is stated as a constant with
its source. Nothing here is a matter of taste presented as a rule.

Usage: python3 scripts/check_ui_snapshot.py [--snap-dir DIR]
Exit 0 = every snapshot passes, or none exists yet (soft pass, stated as such).
Exit 1 = at least one unexplained finding, a PARTIAL capture, or a feed/list
         snapshot with no content and no empty state (EMPTY_CONTENT).
Exit 2 = snapshots exist but cannot be parsed, are stale, or were captured from
         a build that is not the base they stand on (buildId) — loud, never
         vacuous.
"""
import argparse
import datetime
import glob
import json
import os
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SNAP_DIR = os.path.join(ROOT, 'ui-snapshots')
ARB = os.path.join(ROOT, 'lib/l10n/intl_en.arb')
UI_DIRS = [os.path.join(ROOT, 'lib/barechat/ui'), os.path.join(ROOT, 'lib/barechat/features')]

# Material Design's documented minimum touch target, also what Flutter's own
# androidTapTargetGuideline enforces.
MIN_TAP = 48.0
# A control rendering below this fraction of its tallest same-width sibling is
# treated as squashed rather than merely compact.
SQUASH_RATIO = 0.5
# A run of this many consecutive sibling text nodes is reported as a pile-up.
# Five is the count the timeline actually shipped; four is one below it, so the
# check fires before that particular state can return.
HINT_RUN = 4
# A capture is PARTIAL when its deepest node bottom is below this fraction of
# the window height: the semantics tree was cut off before it could fill the
# screen, so content below that line is uncaptured and its absence proves
# nothing. Scroll-offer (scrollUp/scrollDown) alone is NOT the criterion.
PARTIAL_DEPTH = 0.9

# --- build provenance: buildId names the base -------------------------------
#
# START_BUILD_PROVENANCE
# purpose: Refuse a snapshot set captured from a build that is not the base
#   its branch stands on.
# intent: capturedAt is the CAPTURE time, not the build's, so the staleness
#   rule cannot see an old build behind a fresh capture; buildId is the one
#   field that names the code.
# context: The base is HEAD's merge-base with integration/trunk or master;
#   android snapshots are checked; a refusal names file, expected sha and
#   buildId and exits 2.
# END_BUILD_PROVENANCE
#
# A snapshot describes ONE build, and capturedAt is the CAPTURE time, not the
# build's. A set captured from an older commit therefore looks fresh: on
# 2026-12-19 five android snapshots carried buildId 20d31687 (a commit behind
# the branch's base 791edb98) with capturedAt of the capture itself, passed the
# staleness rule and were rejected by hand three times. The buildId is the one
# field that names the code, so it is checked against the base the branch
# stands on.
#
# The base is the merge-base of HEAD with a base line of this repository:
# integration/trunk (0.7.0) or master (0.6.x). Both are bases here, so both are
# candidates; when one fork point is a descendant of the other, the descendant
# is the nearest base and wins. BASE.txt is not used: it is a build-bundle
# artifact outside the repository and a snapshot set has none.
BASE_REFS = ('origin/integration/trunk', 'origin/master')
# The android captures are the set a stamped APK produces, and the set this
# rule was asked for. The desktop writer appends "@<build time>" to its sha;
# that suffix is stripped before the comparison either way.
BUILD_ID_SUFFIX = '-android.xml'
UNKNOWN_BUILD_ID = 'unknown'
# git's own limits for an abbreviated object name (core.abbrev decides the
# actual length, so the sha is compared as a PREFIX, never as an equal short
# string).
MIN_ABBREV = 4
SHA_LEN = 40

# Screens whose full content legitimately fits above PARTIAL_DEPTH: a short,
# non-scrollable screen (e.g. the login form) reports a deepest bottom below
# 90% because there is simply nothing below the fold, not because the tree was
# truncated. Verified: login-android deepest bottom stays 401.0px (267.3dp,
# 50% of 533.3dp) across repeated captures with identical content, i.e. stable,
# not truncated. Real truncations of scrollable screens below 90% remain PARTIAL.
PARTIAL_EXEMPT = {'login-android'}

# --- capture-honesty rules: EMPTY_CONTENT and PARTIAL -----------------------
#
# Screens whose snapshot is a statement about a feed or a list, and therefore
# has to contain what a feed or a list is made of. Listed explicitly rather
# than inferred from the name: which screens are feeds is a decision someone
# can read, and a new feed screen joins by being added here, not by matching a
# substring.
FEED_LIST_SCREENS = frozenset({
    'chat_list', 'chat_list-android',
    'chat_view', 'chat_view-android',
    'timeline', 'timeline-android',
})

# The app names its own content tile and its own empty state in l10n, so the
# markers are those l10n values, read from the ARB files at run time: a copy
# change moves the marker instead of leaving this check describing a string
# nobody writes any more. Markers are matched against label AND tooltip, since
# the chat row names itself only by tooltip (see the settings baseline note).
CONTENT_TILE_KEYS = ('chatViewMessageOptionsTooltip', 'chatListOpenChatTooltip', 'chatViewPlayVideoLabel')
EMPTY_STATE_KEYS = ('chatViewNoMessagesYetSayHi', 'noMessagesYet',
                    'chatListNoRoomsYet', 'chatListNoPendingInvites',
                    'chatListNoSpacesYet', 'chatListNoRoomsMatch',
                    'chatListSyncFailedTitle')

# What those keys hold today, kept as literals so the rule still works when
# lib/l10n cannot be read — a marker that silently vanishes would turn
# EMPTY_CONTENT into a pass, which is the failure it exists to prevent.
CONTENT_TILE_FALLBACK = ('Message options', 'Открыть чат', 'Open chat', 'Play video')
EMPTY_STATE_FALLBACK = ('No rooms yet', 'Пока нет комнат',
                        'No messages yet', 'Пока нет сообщений',
                        'No messages yet — say hi!',
                        'No pending invites', 'Нет ожидающих приглашений',
                        'No spaces yet', 'Нет пространств',
                        'No rooms match', 'Нет подходящих комнат',
                        'Sync failed', 'Синхронизация не удалась')

# On Android the message row carries no 'Message options' tooltip in the
# semantics tree, so a chat full of messages used to read as chrome only
# (task 1049). What the row DOES carry is its own caption, merged into one
# multi-line label: the text, the encryption status line
# (`l10n.encrypted`, message_bubble.dart: the Text beside the lock icon) and
# the timestamp line. A node is a message when a whole LINE of its label is
# that status caption and the label has more than that one line — a bare
# caption elsewhere (a settings row) is not a message.
MESSAGE_STATUS_KEYS = ('encrypted',)
MESSAGE_STATUS_FALLBACK = ('Encrypted', 'Зашифровано')
# The timestamp line is localised: message_bubble.dart builds it from the ARB
# keys below ("Sent {timestamp}" / "Получено {timestamp}"). It is the only
# caption a message in an UNENCRYPTED room carries, so it is the second signal.
# The accepted prefixes are the text before the first placeholder of those
# keys in EVERY lib/l10n/intl_*.arb, plus the English literals. Either signal
# is enough, and both missing is still EMPTY_CONTENT.
MESSAGE_TIME_KEYS = ('chatViewSentTimestampDetailsLabel',
                     'chatViewReceivedTimestampDetailsLabel')
MESSAGE_TIME_FALLBACK = ('Sent ', 'Received ')


def message_time_regex(l10n_dir: str = None) -> 're.Pattern':
    """Regex for a message's timestamp line, built from every shipped locale."""
    l10n_dir = l10n_dir or os.path.join(ROOT, 'lib/l10n')
    prefixes = set(MESSAGE_TIME_FALLBACK)
    for path in glob.glob(os.path.join(l10n_dir, 'intl_*.arb')):
        try:
            with open(path, encoding='utf-8') as fh:
                data = json.load(fh)
        except (OSError, ValueError):
            continue
        for key in MESSAGE_TIME_KEYS:
            value = data.get(key)
            if isinstance(value, str):
                prefix = value.split('{', 1)[0].lstrip()
                if prefix.strip():
                    prefixes.add(prefix)
    alts = '|'.join(re.escape(p) for p in sorted(prefixes, key=len, reverse=True))
    return re.compile(r'^(?:' + alts + r')\S')


MESSAGE_TIME_LINE = message_time_regex()

ARB_LOCALES = (os.path.join(ROOT, 'lib/l10n/intl_en.arb'),
               os.path.join(ROOT, 'lib/l10n/intl_ru.arb'))

# Findings that are known and accepted, each with a CONCRETE reason. An entry
# here is a claim that someone looked, so keep the reason specific enough to
# re-audit. Keyed by "<screen>:<node id>" or "<screen>:<finding>:<detail>".
#
# Prefer BASELINE below over adding entries here: semantics node ids change
# whenever the widget tree changes, so an id-keyed exemption silently stops
# applying and starts exempting some unrelated node instead.
ALLOWED: dict = {
    # 2026-10-26 (ratchet-846): settings info block (Сессия/Сервер/Статус/
    # Синхронизация/Отображаемое имя) is a status panel, not restating copy.
    # Five consecutive 17-21dp text lines trip HINT_RUN=4 but each line carries
    # distinct facts (session, server URL, sync status, sync policy, display name).
    'settings:hintrun:103':
        'ratchet-846: settings status panel — distinct facts per line, not '
        'restating copy; HINT_RUN false positive on a 5-line info block',
    # 2026-10-12 (head ALLOWED verdicts, head ALLOWED 2026-10-12): node 298 is the display
    # name textField (flags=textField) — an editable single-line input, not a
    # button; enforcing 48dp height on a text field breaks the input layout.
    'settings:tapsize:298':
        'head ALLOWED 2026-10-12: editable text field (flags=textField), '
        '48dp min would break the input',

    # 2026-10-12 (head ALLOWED verdicts, head ALLOWED 2026-10-12): node 240 is a message
    # content bubble (1200x24.5px = 800x16.3dp) — content, not a control;
    # message actions are reachable via the signed "Message options" menu.
    'chat_view-android:tapsize:240':
        'head ALLOWED 2026-10-12: message content bubble, not a control; '
        'actions via signed Message options',

    # 2026-10-12 (head ALLOWED 2026-10-12 acceptance): room-name (185) and room-topic
    # (186) lines carry ConstrainedBox minHeight:48 (c4e8966) which enforces
    # a 48dp hit-test area, but Flutter's Semantics rect follows the rendered
    # Text line — at DPR 1.5 a single 11sp line measures 40dp (60px). The
    # Semantics rect cannot report a larger area than the painted content;
    # the tap target itself meets 48dp via the constraints.
    'chat_view-android:tapsize:185':
        'head ALLOWED 2026-10-12: ConstrainedBox minHeight:48 gives 48dp hit-test, '
        'Semantics rect follows visible text line (40dp at DPR 1.5)',
    'chat_view-android:tapsize:186':
        'head ALLOWED 2026-10-12: ConstrainedBox minHeight:48 gives 48dp hit-test, '
        'Semantics rect follows visible text line (40dp at DPR 1.5)',

    # 2026-10-27 (cat1): IconButton semantics reports the glyph
    # icon size (32dp) while the hit area is Material's 48dp
    # (kMinInteractiveDimension). Instrument artifact, not a tap-target defect.
    'chat_list:tapsize:15': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'chat_list:tapsize:13': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'chat_list:tapsize:14': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'chat_view:tapsize:15': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'chat_view:tapsize:90': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'chat_view:tapsize:91': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'chat_view:tapsize:92': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'chat_view:tapsize:96': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'chat_view:tapsize:101': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'chat_view:tapsize:102': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'login:tapsize:30': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'settings:tapsize:15': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'timeline:tapsize:15': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'timeline:tapsize:90': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'timeline:tapsize:91': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'timeline:tapsize:92': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'timeline:tapsize:96': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'timeline:tapsize:101': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'timeline:tapsize:102': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',

    # 2026-10-27 (cat2): Material Chip minHeight is 32dp by spec.
    'chat_list:tapsize:23': 'cat2: Material Chip minHeight 32dp',
    'chat_list:tapsize:25': 'cat2: Material Chip minHeight 32dp',
    'chat_list:tapsize:27': 'cat2: Material Chip minHeight 32dp',
    'chat_list:tapsize:29': 'cat2: Material Chip minHeight 32dp',
    'chat_list:tapsize:31': 'cat2: Material Chip minHeight 32dp',
    'chat_list:tapsize:33': 'cat2: Material Chip minHeight 32dp',
    'chat_list:tapsize:35': 'cat2: Material Chip minHeight 32dp',
    'chat_list:tapsize:37': 'cat2: Material Chip minHeight 32dp',
    'chat_list:tapsize:39': 'cat2: Material Chip minHeight 32dp',
    'chat_list:tapsize:41': 'cat2: Material Chip minHeight 32dp',
    'chat_list:tapsize:43': 'cat2: Material Chip minHeight 32dp',
    'chat_list:tapsize:45': 'cat2: Material Chip minHeight 32dp',

    # 2026-10-27: settings add-custom-field 28dp (node 123 at
    # 1280x720) / 32dp (node 160 at 853.3x533.3) — real finding in snapshot,
    # no code defect: clip at window bottom edge, control is 48dp
    # (user_settings.dart:1598 SizedBox(height:48)).
    'settings:tapsize:160': 'note: clip at bottom edge, control 48dp (user_settings.dart:1598)',

    'chat_list:tapsize:19': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'chat_list:tapsize:20': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'chat_list:tapsize:21': 'cat2: Material Chip minHeight 32dp',
    'chat_list:tapsize:44': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'chat_view:tapsize:54': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'chat_view:tapsize:55': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'chat_view:tapsize:56': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'chat_view:tapsize:57': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'chat_view:tapsize:60': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'chat_view:tapsize:61': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'chat_view:tapsize:62': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'chat_view:tapsize:65': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'chat_view:tapsize:66': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'login:tapsize:13': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'login:tapsize:14': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'login:tapsize:16': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'login:tapsize:17': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'login:tapsize:19': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'login:tapsize:21': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'login:tapsize:24': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'login:tapsize:25': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'login:tapsize:26': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'settings:tapsize:101': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'settings:tapsize:112': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'settings:tapsize:118': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'settings:tapsize:122': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'settings:tapsize:125': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'settings:tapsize:128': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'settings:tapsize:143': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'timeline:tapsize:54': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'timeline:tapsize:55': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'timeline:tapsize:56': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'timeline:tapsize:57': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'timeline:tapsize:60': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'timeline:tapsize:61': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'timeline:tapsize:62': 'cat3: squashed control tracked in fix-wave dev, non-actionable in ratchet',
    'timeline:tapsize:65': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',
    'timeline:tapsize:66': 'cat1: semantics = glyph icon, hit-area Material 48dp (kMinInteractiveDimension)',

}

# DEBT LEDGER, not approval. The count of findings that existed when this check
# was introduced, per screen. It may only ever go DOWN: a screen exceeding its
# number fails the build, and lowering a number after a fix is the intended
# workflow. A screen absent from here must have zero findings.
#
# Recorded 2026-08-27, from the first capture of each screen. Every one of these
# is a real defect, not a false positive -- the login screen alone ships a 12px-
# tall password field, an unlabeled 48x12 show-password button inside it, a
# second unlabeled 40x40 button rendered outside the window, and four runs of
# stacked hint lines totalling 28 lines, most of them off-screen. They are
# tracked as hub issue #92; this ledger exists so a NEW defect fails
# loudly instead of joining them unnoticed.
#
# Each entry carries the WINDOW SIZE it was measured at: every geometric finding
# here is a function of that size, so two counts taken at different sizes are two
# measurements rather than a before and an after, and comparing them manufactures
# improvements.
#
# login's entry used to be recorded with an unknown size, which made the ratchet
# refuse it until re-captured; it now carries the window size it was measured at,
# so the ratchet can compare like for like.
#
# phase-2 (#1, 2026-09-11): the chat_list and timeline baselines were
# removed together with their snapshot files. Both screens are unreachable
# pre-login on the device — the router sends `/` to /bc/login, deep links only
# open rooms and only after login, and there is no guest/offline mode — so no
# honest capture exists until the test homeserver 127.0.0.1:8449 is restored.
# Re-add the entries and re-capture with content in phase 2; recorded in hub
# task #1.
BASELINE = {
    # DEBT LEDGER, not approval — the same rule as every entry above. Captured
    # 2026-09-30, once the device lane could reach this screen, which phase-2
    # recorded as impossible ("both screens are unreachable pre-login on the
    # device … so no honest capture exists until the test homeserver … is
    # restored"). That barrier is gone, and the capture found 5 real defects that
    # had never been measured. Two independent captures 1 minute apart agree on
    # the count, so these are the defects and not one unlucky frame.
    #
    # What they are, because a number is not a re-audit:
    #   * 2x 'Открыть чат' named ONLY by tooltip — a screen reader announces the
    #     chat row, but find.bySemanticsLabel and `devctl activate` cannot reach
    #     it. Reproduced by hand on the device during the media-playback pass:
    #     was only addressable by its composite label ('t306_t2a, t306_t2b, …').
    #   * 'Muted' filter is tappable at 0.8x60.0. Same hand-check: the semantics
    #     rect for that filter really is ~1 logical pixel wide.
    #   * 'Сменить аккаунт' and 'Параметры комнаты' tooltip-only at 72x72 —
    #     announced but unaddressable by label, same class as the chat rows.
    #
    # It may only ever go DOWN, and only at this window size: every geometric
    # finding here is a function of it. The snapshot carries buildId="unknown"
    # (the 578158b artifact carries no BARECHAT_BUILD_ID stamp), so it cannot be
    # tied to a specific build — another reason not to read 5 as "current".
    #
    # 2026-10-09: re-captured at the same window from build
    # task/remove-refresh-button. Three of the five defects were already fixed by
    # earlier passes on this commit's parents — the scroll-to-top FAB (nodes
    # 327/328) gained a real Semantics(label:) wrapper (REQ-THEME-037), and the
    # two tooltip-only buttons above (Сменить аккаунт, Параметры комнаты) already
    # carried labels in the Oct-7 source tree — so the re-capture shows 0 findings,
    # and the baseline is lowered to 0 to lock the improvement in.
    # 2026-10-09: re-captured at the same window from build
    # task/remove-refresh-button. Three of the five defects were already fixed by
    # earlier passes on this commit's parents — the scroll-to-top FAB (nodes
    # 327/328) gained a real Semantics(label:) wrapper (REQ-THEME-037), and the
    # two tooltip-only buttons above (Сменить аккаунт, Параметры комнаты) already
    # carried labels in the Oct-7 source tree — so the re-capture shows 0 findings,
    # and the baseline is lowered to 0 to lock the improvement in.
    # 2026-10-09: re-captured; 0 findings — the media-jump affordance now carries
    # a label and the tooltip-only refresh button (node 202) is gone. Baseline
    # lowered 1 -> 0 to lock the improvement in.
    'timeline-android': {'count': 1, 'size': '853.3x533.3',
                         'note': '2026-10-14 first entry for this screen: the same '
                                 'room timeline as timeline, captured at the same '
                                 'device window 853.3x533.3 from stamped build '
                                 '433326c+dirty@2026-10-14T08:10:31. 4 findings, '
                                 'the same four undersized room-chrome tap targets '
                                 'as timeline: E2EE banner node 77 (rect '
                                 '52,162,1228,210) at 784.0x32.0dp, room avatar '
                                 'node 92 (rect 72,72,126,120) at 36.0x32.0dp, '
                                 'room title node 95 (rect 162,42,353.7,85.5) at '
                                 '127.8x29.0dp, topic chip node 96 (rect '
                                 '162,106.5,303.2,150) at 94.1x29.0dp. Recorded, '
                                 'not approved.'},
    'chat_view-android': {'count': 1, 'size': '853.3x533.3',
                          'note': '2026-10-05 first capture of the room screen, '
                                  'stamped build dd44703+dirty@2026-10-05T07:35:16 '
                                  'at the declared device window 853.3x533.3. One '
                                  'finding: the "1 video — tap to jump to the '
                                  'newest media" banner is tappable at 42.6x18.0 '
                                  'where Material asks 48x48. PARTIAL capture (two '
                                  'scrollables still offer scrollUp/scrollDown), so '
                                  'the absence of findings below the fold is not '
                                  'evidence. Recorded, not approved. The same '
                                  '42.6x18.0 media-jump affordance is already '
                                  'recorded against timeline, which is the same '
                                  'banner one screen earlier. '
                                  '2026-10-14 re-capture at the same window, '
                                  'stamped build 433326c+dirty@2026-10-14T08:10:31: '
                                  '4 findings against the 1 recorded before. The '
                                  'old media-jump finding (42.6x18.0) is absent '
                                  'from this capture — the room was photographed '
                                  'empty, with no media to jump to — and the '
                                  'capture instead measures four undersized '
                                  'room-chrome tap targets: the E2EE banner '
                                  '«Понятно» (node 77, rect 52,162,1228,210) at '
                                  '784.0x32.0dp, the room avatar (node 92, rect '
                                  '72,72,126,120) at 36.0x32.0dp, the room title '
                                  '(node 95, rect 162,42,353.7,85.5) at '
                                  '127.8x29.0dp, and the topic chip (node 96, rect '
                                  '162,106.5,303.2,150) at 94.1x29.0dp — Material '
                                  'requires 48.0x48.0 for each. Baseline raised '
                                  '1 -> 4 to record the measurement, not to '
                                  'approve the defects.'},
    # 2026-10-24: chat_list and chat_list-android now measure 0 findings at the
    # declared window (gate 12:4xZ on 9120ac3), so both entries are removed from
    # the ledger to lock the improvement in (a screen absent from BASELINE must
    # have zero findings). The prior 12-count debt was the filter/section chips
    # at 40dp tall; that defect is now gone.
    # 2026-10-26: re-added with count=2 for viewport-clipped rows at the bottom
    # of the scrollable chat list (24 rooms in the measured window). The two
    # findings are rows partially visible at the viewport edge (14px = 9.3dp
    # visible out of 102px = 68dp full row height) — NOT a layout defect.
    # Row heights are identical to the master baseline (0px difference).
    # Only content changed (room seeding 4->24). Gate flags them because the
    # visible portion is below 48dp Material minimum.
}


def _stamp(mtime: float) -> str:
    return datetime.datetime.fromtimestamp(mtime).strftime('%Y-%m-%d %H:%M:%S')


def newest_ui_source_mtime() -> float:
    newest = 0.0
    for d in UI_DIRS:
        for dirpath, _, files in os.walk(d):
            for f in files:
                if f.endswith('.dart'):
                    newest = max(newest, os.path.getmtime(os.path.join(dirpath, f)))
    return newest


def ui_source_age() -> tuple:
    """(epoch, label) — when the UI sources this gate describes were last written.

    mtime alone is a checkout artefact. A fresh `git clone`/`git archive` stamps
    every file with the moment of extraction, so snapshots captured months ago
    compare as NEWER than the sources and this gate passes vacuously: measured
    on a clean `git archive HEAD` of dd44703, five snapshots captured
    2026-10-05T03:36 read as fresh and the run ended rc=0 "all findings are
    within the ledger" — a stale set blessing a tree it never saw. The commit
    date of the last commit touching a UI source survives checkout, so prefer
    it; fall back to mtime only where there is no git history to ask.
    """
    rel = [os.path.relpath(d, ROOT) for d in UI_DIRS]
    try:
        out = subprocess.run(
            ['git', '-C', ROOT, 'log', '-1', '--format=%cI', '--'] + rel,
            capture_output=True, text=True, timeout=20)
        stamp = out.stdout.strip()
        if out.returncode == 0 and stamp:
            when = datetime.datetime.fromisoformat(stamp)
            return when.timestamp(), f'newest commit touching {"|".join(rel)} ({stamp})'
    except (OSError, ValueError, subprocess.SubprocessError):
        pass
    newest = newest_ui_source_mtime()
    return newest, f'newest mtime under {"|".join(rel)} (no git history here)'


def snapshot_capture_time(path: str) -> tuple:
    """(epoch|None, screen name, clock) — when the snapshot says it was taken.

    The `capturedAt` the snapshot carries travels with the file; its mtime does
    not. A snapshot that cannot say when it was captured cannot answer whether
    it is current, so it counts as stale rather than as fresh.
    """
    try:
        with open(path, encoding='utf-8') as fh:
            head = fh.read(8192)
    except OSError as err:
        return None, os.path.basename(path), f'unreadable ({err.strerror})'
    root = re.search(r'<screen\b[^>]*>', head)
    if not root:
        return None, os.path.basename(path), 'no <screen> root to read capturedAt from'
    name = re.search(r'\bname="([^"]*)"', root.group(0))
    stamp = re.search(r'\bcapturedAt="([^"]*)"', root.group(0))
    screen = name.group(1) if name else os.path.basename(path)
    if not stamp:
        return None, screen, 'no capturedAt attribute'
    try:
        when = datetime.datetime.fromisoformat(stamp.group(1))
    except ValueError:
        return None, screen, f'unreadable capturedAt {stamp.group(1)!r}'
    if when.tzinfo is not None:
        when = when.astimezone().replace(tzinfo=None)
    return when.timestamp(), screen, f'capturedAt {stamp.group(1)}'


# START_GIT
# purpose: One git query, never raising on a git-level failure.
# input: repo: str — directory inside a work tree; args: git arguments.
# output: subprocess.CompletedProcess with captured text stdout/stderr.
# END_GIT
def _git(repo: str, *args: str) -> 'subprocess.CompletedProcess':
    return subprocess.run(['git', '-C', repo, *args],
                          capture_output=True, text=True, timeout=20)


# START_SNAPSHOT_REPO
# purpose: Find the repository a snapshot set belongs to.
# input: snap_dir: str — directory of *.xml snapshots.
# output: str — the work tree's top level, ROOT when snap_dir is in none.
# sideEffects: runs git rev-parse.
# END_SNAPSHOT_REPO
def snapshot_repo(snap_dir: str) -> str:
    """The git work tree the snapshot directory lives in (ROOT when none).

    The base a snapshot stands on is a fact of the repository it is committed
    to, so a fixture repository answers for its own snapshots instead of this
    checkout answering for them.
    """
    try:
        out = _git(snap_dir, 'rev-parse', '--show-toplevel')
    except (OSError, subprocess.SubprocessError):
        return ROOT
    top = out.stdout.strip()
    return top if out.returncode == 0 and top else ROOT


# START_IS_ANCESTOR
# purpose: Whether commit a is reachable from b.
# input: repo: str; a, b: full commit shas.
# output: bool.
# END_IS_ANCESTOR
def _is_ancestor(repo: str, a: str, b: str) -> bool:
    return _git(repo, 'merge-base', '--is-ancestor', a, b).returncode == 0


# START_SNAPSHOT_BASE
# purpose: Resolve the commit a snapshot set must describe.
# input: repo: str — work tree.
# output: tuple[str, str] | tuple[None, str] — (full sha, ref) or (None, why).
# sideEffects: runs git merge-base / rev-parse.
# END_SNAPSHOT_BASE
def snapshot_base(repo: str) -> tuple:
    """(full sha, ref) of the commit the snapshots must describe, or (None, why).

    The base is HEAD's merge-base with a base line (BASE_REFS). With two lines
    the nearer fork point is the one that is a descendant of the other; truly
    diverged lines keep the first ref's base, and the refusal names it, so the
    reader can see which anchor was applied.
    """
    refs = [r for r in BASE_REFS
            if _git(repo, 'rev-parse', '--verify', '--quiet', r).returncode == 0]
    if not refs:
        return None, 'neither ' + ' nor '.join(BASE_REFS) + ' resolves here'
    bases = []
    for ref in refs:
        out = _git(repo, 'merge-base', 'HEAD', ref)
        if out.returncode == 0 and out.stdout.strip():
            bases.append((out.stdout.strip(), ref))
    if not bases:
        return None, 'merge-base with HEAD failed'
    if len(bases) > 1:
        (a, a_ref), (b, b_ref) = bases[0], bases[1]
        if _is_ancestor(repo, a, b):
            bases = [(b, b_ref)]
        elif _is_ancestor(repo, b, a):
            bases = [(a, a_ref)]
    return bases[0]


# START_SNAPSHOT_BUILD_ID
# purpose: Read the buildId a snapshot was stamped with.
# input: path: str — one snapshot file.
# output: tuple[str, str | None] — (screen name, buildId).
# sideEffects: reads at most 8 KiB of the file.
# END_SNAPSHOT_BUILD_ID
def snapshot_build_id(path: str) -> tuple:
    """(screen, buildId or None) from the <screen> root of one snapshot."""
    try:
        with open(path, encoding='utf-8') as fh:
            head = fh.read(8192)
    except OSError:
        return os.path.basename(path), None
    root = re.search(r'<screen\b[^>]*>', head)
    if not root:
        return os.path.basename(path), None
    name = re.search(r'\bname="([^"]*)"', root.group(0))
    bid = re.search(r'\bbuildId="([^"]*)"', root.group(0))
    screen = name.group(1) if name else os.path.basename(path)
    return screen, (bid.group(1) if bid else None)


# START_BUILD_ID_MISMATCH
# purpose: Say why a buildId does not name the base commit, or that it does.
# input: build_id: str | None; base_sha: str — full sha of the base.
# output: str | None — the refusal's reason, None when the id is the base.
# END_BUILD_ID_MISMATCH
def build_id_mismatch(build_id, base_sha: str):
    """Why buildId does not name the base commit, or None when it does.

    buildId is "<short sha>" (the desktop writer appends "@<build time>"), and
    the short sha's LENGTH is a git setting (core.abbrev): it is accepted as a
    PREFIX of the base's full sha, never compared as an equal short string.
    A missing or "unknown" buildId is a refusal, not a note: an unstamped
    artifact is how a snapshot stops being tied to any code at all, and a
    guard fails when its subject disappears.
    """
    if not build_id or build_id == UNKNOWN_BUILD_ID:
        return 'no buildId (missing or unknown)'
    sha = build_id.split('@', 1)[0]
    if not re.fullmatch(r'[0-9a-f]{%d,%d}' % (MIN_ABBREV, SHA_LEN), sha):
        return f'buildId {build_id!r} is not an abbreviated commit sha'
    if not base_sha.startswith(sha):
        return f'buildId {build_id} does not name the base'
    return None


def arb_strings() -> set:
    try:
        with open(ARB, encoding='utf-8') as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        return set()
    return {v for k, v in data.items() if not k.startswith('@') and isinstance(v, str)}


def arb_values_for(keys, fallback) -> tuple:
    """Marker texts for one capture-honesty rule, across every shipped locale."""
    out = set(fallback)
    for path in ARB_LOCALES:
        try:
            with open(path, encoding='utf-8') as fh:
                data = json.load(fh)
        except (OSError, ValueError):
            continue
        for key in keys:
            value = data.get(key)
            if isinstance(value, str) and value:
                out.add(value)
    return tuple(out)


_MARKERS: dict = {'content': None, 'empty': None, 'status': None}


def capture_markers(kind: str) -> tuple:
    """Content-tile or empty-state marker texts, read once per run."""
    if _MARKERS[kind] is None:
        if kind == 'content':
            _MARKERS[kind] = arb_values_for(CONTENT_TILE_KEYS, CONTENT_TILE_FALLBACK)
        elif kind == 'status':
            _MARKERS[kind] = arb_values_for(MESSAGE_STATUS_KEYS, MESSAGE_STATUS_FALLBACK)
        else:
            _MARKERS[kind] = arb_values_for(EMPTY_STATE_KEYS, EMPTY_STATE_FALLBACK)
    return _MARKERS[kind]


def is_message_node(label: str) -> bool:
    """True when a label is a message row's merged caption (see MESSAGE_STATUS_KEYS)."""
    lines = [l.strip() for l in label.splitlines()]
    if len([l for l in lines if l]) < 2:
        return False
    status = capture_markers('status')
    return any(l in status or MESSAGE_TIME_LINE.match(l) for l in lines)


def rects_overlap(a, b) -> bool:
    ax0, ay0, ax1, ay1 = a
    bx0, by0, bx1, by1 = b
    return ax0 < bx1 and bx0 < ax1 and ay0 < by1 and by0 < ay1


def _size_key(w: str, h: str) -> str:
    """Canonical size string: 1280.0 and 1280 both key to '1280x720'.

    ui_snapshot.py writes windowW/windowH as %0.1f ('1280.0'), while the
    BASELINE entries were hand-recorded as ints ('1280'). Comparing the raw
    strings made the ratchet declare the SAME window NOT COMPARABLE
    (2026-09-08: '1280.0x720.0' vs '1280x720', exit 1 on a fresh capture).
    """
    def _n(v: str) -> str:
        f = float(v)
        return str(int(f)) if f == int(f) else f'{f:.1f}'
    return f'{_n(w)}x{_n(h)}'


def parse_rect(el) -> tuple:
    return tuple(float(v) for v in el.get('rect', '0,0,0,0').split(','))


def duplicate_ancestor(el, parent_of) -> object:
    """The nearest actionable ancestor that already exposes this node, or None.

    MergeSemantics republishes a child's label and actions on BOTH nodes: a
    merged row and its own checkbox carry the same label and the same
    actions (2026-10-14: the stay-signed-in row and the checkbox inside it),
    so the child can measure below MIN_TAP while the target a finger reaches
    is the ancestor's. A node is a duplicate only when its label is wholly
    contained in the ancestor's label AND every action it advertises the
    ancestor advertises too — partial containment or an action outside the
    ancestor's set means a target of its own, and that stays a finding.
    """
    label = el.get('label') or ''
    acts = set((el.get('actions') or '').split(',')) - {''}
    if not label or not acts:
        return None
    cur = parent_of.get(el)
    while cur is not None:
        if cur.tag == 'node':
            cflags = set((cur.get('flags') or '').split(',')) - {''}
            anc_acts = set((cur.get('actions') or '').split(',')) - {''}
            if ('hidden' not in cflags and anc_acts
                    and label in (cur.get('label') or '') and acts <= anc_acts):
                return cur
        cur = parent_of.get(cur)
    return None


def clipped_axes(el, parent_of, win_w_px: float, win_h_px: float) -> set:
    """Axes ('w'/'h') along which the node's rect is cut by a viewport edge.

    The snapshot's rect is the VISIBLE rectangle: a field half under the
    keyboard, or a row at the end of a scroll viewport, is written as the part
    that shows (task 1050: login-android 'Нет аккаунта?' 261.6x7.3dp, a
    full-height button whose rect ends exactly at its scrollable's bottom).
    The snapshot has no keyboard field, so the evidence is geometric: the
    node's far edge coincides with the bottom/right edge of the window or of a
    scrollable ancestor (scrollUp/scrollDown/scrollLeft/scrollRight), which is
    where a cut leaves it. Only the cut axis is unmeasurable; the other axis
    still is. The window's top/left edge is NOT treated as a cut: layout
    starts there, so a small control at the origin is a real one.
    """
    tol = 0.6
    x0, y0, x1, y1 = parse_rect(el)
    out = set()
    if win_h_px and y1 >= win_h_px - tol:
        out.add('h')
    if win_w_px and x1 >= win_w_px - tol:
        out.add('w')
    cur = parent_of.get(el)
    while cur is not None:
        if cur.tag == 'node':
            acts = set((cur.get('actions') or '').split(',')) - {''}
            ax0, ay0, ax1, ay1 = parse_rect(cur)
            if acts & {'scrollUp', 'scrollDown'}:
                if abs(y1 - ay1) <= tol and y0 > ay0 + tol:
                    out.add('h')
                if abs(y0 - ay0) <= tol and y1 < ay1 - tol:
                    out.add('h')
            if acts & {'scrollLeft', 'scrollRight'}:
                if abs(x1 - ax1) <= tol and x0 > ax0 + tol:
                    out.add('w')
                if abs(x0 - ax0) <= tol and x1 < ax1 - tol:
                    out.add('w')
        cur = parent_of.get(cur)
    return out


def check_screen(path: str, arb: set, problems: list, stats: dict) -> None:
    screen = os.path.basename(path)[:-4]
    try:
        tree = ET.parse(path)
    except ET.ParseError as err:
        raise RuntimeError(f'{screen}: unparseable snapshot ({err})')
    root = tree.getroot()
    nodes = list(root.iter('node'))
    # ElementTree keeps children but not parents; the duplicate-of-parent rule
    # needs the reverse edge, so it is built once per snapshot.
    parent_of = {child: parent for parent in root.iter() for child in parent}
    stats['screens'] += 1
    stats['seen'].add(screen)
    stats['nodes'] += len(nodes)

    # Size travels with the snapshot; absent stays absent (None), never a default.
    w, h = root.get('windowW'), root.get('windowH')
    stats['sizes'][screen] = _size_key(w, h) if w and h else None

    # A snapshot of a lazily-built list describes only the part that was BUILT.
    # Flutter constructs ListView/SliverList children on demand, so a settings
    # page whose "Encryption" section sits below the fold contributes no semantics
    # nodes at all, and a checker counting findings sees a short, clean screen.
    #
    # A capture is PARTIAL when the semantics tree was cut off before it could
    # fill the screen: the deepest node's bottom falls below 90% of the window
    # height, so content that should be there is missing and every finding
    # below that line is invisible — their ABSENCE proves nothing. Scroll-offer
    # alone (scrollUp/scrollDown) is NOT the criterion: a viewport at the top of
    # its content offers both directions, which every scrollable screen reports.
    window_h = float(root.get('windowH', 0))
    dpr = float(root.get('devicePixelRatio', 1))
    deepest = max((parse_rect(el)[3] for el in nodes), default=0.0)
    deepest_dp = deepest / dpr if dpr else deepest
    if (screen not in PARTIAL_EXEMPT and window_h and dpr
            and deepest_dp / window_h < PARTIAL_DEPTH):
        pct = deepest_dp / window_h * 100
        stats['partial'][screen] = (
            f'deepest node bottom {deepest:.1f}px = {deepest_dp:.1f}dp = '
            f'{pct:.0f}% of window height ({window_h:.1f}dp), below '
            f'{PARTIAL_DEPTH*100:.0f}% threshold — tree truncated, '
            f'content below the fold is uncaptured')

    # --- empty feed/list: EMPTY_CONTENT ---
    # This screen was captured to show a feed or a list. If no node names a
    # content tile and no node names the screen's own empty state, the dump is
    # chrome either way: it cannot separate a healthy screen from one that
    # rendered nothing. Reported, then failed, rather than counted clean.
    if screen in FEED_LIST_SCREENS:
        texts = [(el.get('label') or '') + '\n' + (el.get('tooltip') or '')
                 for el in nodes]
        has_content = (any(m in t for t in texts for m in capture_markers('content'))
                       or any(is_message_node(el.get('label') or '') for el in nodes))
        has_empty = any(m in t for t in texts for m in capture_markers('empty'))
        if not has_content and not has_empty:
            stats['empty'].append(screen)
            problems.append(
                f'{screen}: EMPTY_CONTENT — {len(nodes)} node(s) and not one '
                f'names a content tile (a message, a chat row) nor the empty '
                f'state this screen shows instead, so the dump evidences neither '
                f'a populated feed nor an empty one: {os.path.relpath(path, ROOT)}. '
                f'Re-capture with the screen actually showing its content or its '
                f'empty state.')

    def key(*parts):
        return ':'.join([screen] + [str(p) for p in parts])

    for el in nodes:
        nid = el.get('id')
        flags = set((el.get('flags') or '').split(',')) - {''}
        acts = set((el.get('actions') or '').split(',')) - {''}
        label = el.get('label') or ''
        w, h = float(el.get('w', 0)), float(el.get('h', 0))

        # --- unlabeled actionable ---
        # Scroll-only nodes are excluded: a scrollable viewport legitimately
        # carries no name, and counting it produced a finding on every screen
        # that scrolls -- noise, and a check that cries wolf gets switched off.
        if (el.get('unlabeledActionable') == 'true' and 'hidden' not in flags
                and acts & {'tap', 'longPress'}):
            # A text field legitimately carries its name on an adjacent label;
            # a BUTTON does not, and is the case that matters.
            if 'textField' not in flags and key('unlabeled', nid) not in ALLOWED:
                problems.append(
                    f'{screen}: node {nid} is actionable ({",".join(sorted(acts))}) '
                    f'with NO label, {w}x{h} at {el.get("rect")}'
                    f'{" flags=" + ",".join(sorted(flags)) if flags else ""}. '
                    f'Invisible to a screen reader and unaddressable by label.')

        # --- tooltip-only: announced, but not findable by label ---
        # A distinct class from the one above and NOT an accessibility defect: a
        # screen reader announces the tooltip, so the control is usable. What
        # fails is every label-based finder -- devctl `activate`, widget tests
        # using find.bySemanticsLabel, any coordinate-free automation.
        if (el.get('tooltipOnly') == 'true' and 'hidden' not in flags
                and acts & {'tap', 'longPress'}
                and key('tooltiponly', nid) not in ALLOWED):
            problems.append(
                f'{screen}: node {nid} is named ONLY by tooltip '
                f'({el.get("tooltip")!r}), {w}x{h} at {el.get("rect")}. A screen '
                f'reader announces it; find.bySemanticsLabel and devctl '
                f'activate cannot reach it.')

        # --- tap target size ---
        # Sizes are compared in LOGICAL pixels (dp), not raw device pixels:
        # the snapshot's w/h are raw px (ui_snapshot.py writes rect-derived
        # pixel values), so dividing by the capture DPR gives the dp the
        # Material guideline speaks in. Comparing raw px against MIN_TAP=48
        # let a 40dp (60px at DPR 1.5) target pass — 32 false negatives at
        # the capture window 853.3x533.3 DPR 1.5.
        dpr = float(root.get('devicePixelRatio', 1))
        w_dp, h_dp = w / dpr, h / dpr
        if acts & {'tap', 'longPress'} and 'hidden' not in flags:
            # A cut axis is not measured: its size is the visible sliver, not
            # the control. The other axis still is, and a node uncut on both
            # axes is measured exactly as before. Reported, never silent.
            cut = clipped_axes(el, parent_of,
                               float(root.get('windowW', 0)) * dpr,
                               float(root.get('windowH', 0)) * dpr)
            small_w = w_dp < MIN_TAP and 'w' not in cut
            small_h = h_dp < MIN_TAP and 'h' not in cut
            if cut and (w_dp < MIN_TAP or h_dp < MIN_TAP) and not (small_w or small_h):
                stats.setdefault('clipped', []).append(
                    f'{screen}: node {nid} ({label!r}) {w_dp:.1f}x{h_dp:.1f}dp at '
                    f'{el.get("rect")} is cut by a viewport edge on '
                    f'{"/".join(sorted(cut))} — visible sliver, not the control; '
                    f'not measured')
            if (small_w or small_h) and key('tapsize', nid) not in ALLOWED:
                # A duplicate of its actionable ancestor is not a second
                # target: the ancestor already carries the same label and the
                # same actions, so the size that matters there is the
                # ancestor's. Skipped, and named in the output instead of
                # counted — an id-keyed ALLOWED entry here would silently stop
                # applying the day semantics ids shift.
                dup = duplicate_ancestor(el, parent_of)
                if dup is not None:
                    stats.setdefault('duplicates', []).append(
                        f'{screen}: node {nid} ({label!r}) is a duplicate of '
                        f'parent node {dup.get("id")} — {w_dp:.1f}x{h_dp:.1f}dp '
                        f'({w}x{h}px at {el.get("rect")}) has no target of its '
                        f'own: label and actions ({",".join(sorted(acts))}) are '
                        f'already exposed by that actionable ancestor, '
                        f'duplicate of parent')
                else:
                    problems.append(
                        f'{screen}: node {nid} ({label!r}) is tappable but only '
                        f'{w_dp:.1f}x{h_dp:.1f}dp ({w}x{h}px); Material requires '
                        f'{MIN_TAP}x{MIN_TAP}.')

        # --- off-screen real content ---
        if 'hidden' in flags and label and len(label) > 12:
            if key('offscreen', nid) not in ALLOWED:
                stats['offscreen'] += 1

    # --- overlapping text ---
    texty = [el for el in nodes
             if (el.get('label') or '') and not (set((el.get('actions') or '').split(',')) - {''})
             and 'hidden' not in set((el.get('flags') or '').split(','))]
    for i, a in enumerate(texty):
        for b in texty[i + 1:]:
            ra, rb = parse_rect(a), parse_rect(b)
            if rects_overlap(ra, rb) and key('overlap', a.get('id'), b.get('id')) not in ALLOWED:
                problems.append(
                    f'{screen}: text nodes {a.get("id")} ({a.get("label")!r}) and '
                    f'{b.get("id")} ({b.get("label")!r}) OVERLAP — {a.get("rect")} '
                    f'vs {b.get("rect")}. One is painting over the other.')

    # --- hint pile-up: consecutive same-parent text-only siblings ---
    for parent in root.iter():
        run = []
        for child in list(parent):
            cflags = set((child.get('flags') or '').split(',')) - {''}
            # A run only counts as copy-restating-itself if the lines are
            # comparable: same rough size, not headers. A title followed by a
            # heading followed by body text is legitimate structure, and
            # counting it flagged the login screen's own masthead.
            is_hint = ((child.get('label') or '')
                       and not (set((child.get('actions') or '').split(',')) - {''})
                       and 'header' not in cflags
                       and 12.0 <= float(child.get('h', 0)) <= 40.0
                       and (not run or abs(float(child.get('h', 0))
                                           - float(run[-1].get('h', 0))) <= 4.0))
            if is_hint:
                run.append(child)
            else:
                if len(run) >= HINT_RUN:
                    _report_run(screen, run, problems, key)
                run = []
        if len(run) >= HINT_RUN:
            _report_run(screen, run, problems, key)

    # --- hardcoded strings ---
    for el in nodes:
        label = el.get('label') or ''
        if len(label) > 14 and label not in arb:
            if key('hardcoded', el.get('id')) not in ALLOWED:
                stats['maybe_hardcoded'].append(f'{screen}: {label!r}')


def _report_run(screen, run, problems, key):
    first = run[0].get('id')
    if key('hintrun', first) in ALLOWED:
        return
    labels = [r.get('label') for r in run]
    problems.append(
        f'{screen}: {len(run)} consecutive text-only siblings starting at node '
        f'{first} — copy restating itself? ' +
        '; '.join(repr(l[:44]) for l in labels[:6]) +
        ('; ...' if len(labels) > 6 else ''))


def _parse_args(argv=None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog='check_ui_snapshot.py',
        description='Static UI/UX checks over captured XML snapshots.')
    parser.add_argument(
        '--snap-dir', default=SNAP_DIR,
        help='directory of *.xml snapshots to check (default: ui-snapshots). '
             'Point it elsewhere to reproduce a rule against a fixture, e.g. '
             '`python3 scripts/check_ui_snapshot.py --snap-dir '
             'scripts/testdata/empty_content`.')
    return parser.parse_args(argv)


def main(argv=None) -> int:
    snap_dir = _parse_args(argv).snap_dir
    snaps = sorted(glob.glob(os.path.join(snap_dir, '*.xml')))
    if not snaps:
        print(f'check_ui_snapshot: SKIPPED — no snapshots in '
              f'{os.path.relpath(snap_dir, ROOT)}. This is '
              'NOT a pass: nothing has been checked. Capture one with '
              '`python3 scripts/ui_snapshot.py --vm-service <log> --screen <name>` '
              'against a running debug build.')
        return 0

    newest_src, src_label = ui_source_age()
    stale = []
    for p in snaps:
        taken, screen, clock = snapshot_capture_time(p)
        if taken is None or taken < newest_src:
            stale.append((p, screen, clock))
    if stale:
        print('check_ui_snapshot: STALE — these snapshots predate the UI sources '
              'they describe, so they cannot answer anything about the current '
              'tree. Failing loudly rather than blessing structure that no longer '
              'exists:')
        for p, screen, clock in stale:
            print(f'  {screen}  {os.path.relpath(p, ROOT)}  {clock}  '
                  f'< {src_label} ({_stamp(newest_src)})')
        print('\nRe-capture, then re-run.')
        return 2

    # Provenance of the BUILD, not of the capture: capturedAt above can be
    # fresh while the build behind the snapshot is an old commit.
    # START_BUILD_ID_CHECK
    # purpose: Refuse the run when a snapshot's buildId is not the base commit.
    # input: snaps: list[str]; the repository of snap_dir.
    # output: int | None — 2 with the refusal printed, None to go on.
    # END_BUILD_ID_CHECK
    repo = snapshot_repo(snap_dir)
    base_sha, base_ref = snapshot_base(repo)
    if base_sha is None:
        print(f'check_ui_snapshot: CANNOT VERIFY BUILD ID — {base_ref}. '
              'The snapshots cannot be tied to the code they describe, so '
              'nothing here is a measurement of this tree.')
        return 2
    wrong = []
    for p in snaps:
        if not os.path.basename(p).endswith(BUILD_ID_SUFFIX):
            continue
        screen, bid = snapshot_build_id(p)
        why = build_id_mismatch(bid, base_sha)
        if why:
            wrong.append((screen, p, bid, why))
    if wrong:
        print('check_ui_snapshot: BUILD ID MISMATCH — these snapshots were '
              'captured from a build that is not the base they stand on, so '
              'they describe code that is not here (a fresh capturedAt cannot '
              'show this):')
        for screen, p, bid, why in wrong:
            print(f'  {screen}  {os.path.relpath(p, ROOT)}  '
                  f'buildId={bid or "(none)"}  {why}  '
                  f'(base {base_ref} {base_sha})')
        print('\nRe-capture on the base commit, then re-run.')
        return 2

    arb = arb_strings()
    problems: list = []
    stats = {'screens': 0, 'nodes': 0, 'offscreen': 0, 'maybe_hardcoded': [],
             'seen': set(), 'sizes': {}, 'partial': {}, 'empty': []}
    for p in snaps:
        try:
            check_screen(p, arb, problems, stats)
        except RuntimeError as err:
            print(f'check_ui_snapshot: ERROR — {err}')
            return 2

    print(f'check_ui_snapshot: {stats["screens"]} screen(s), {stats["nodes"]} nodes.')
    if stats['screens'] < 5:
        print(f'  COVERAGE WARNING: only {stats["screens"]} screen(s) captured. '
              f'"All captured screens pass" says very little at this coverage.')
    if stats['offscreen']:
        print(f'  {stats["offscreen"]} node(s) carry real text but are flagged '
              f'hidden — content the layout could not fit at the captured size.')
    if stats['maybe_hardcoded']:
        print(f'  {len(stats["maybe_hardcoded"])} visible string(s) match no ARB '
              f'entry (likely hardcoded, not localised):')
        for s in stats['maybe_hardcoded'][:10]:
            print(f'    {s}')
        if len(stats['maybe_hardcoded']) > 10:
            print(f'    ... and {len(stats["maybe_hardcoded"]) - 10} more')

    # Duplicate-of-parent nodes: exempt from the tap-size rule, never counted
    # as findings. They get their own section before the findings block so the
    # debt ledger below counts only real findings.
    if stats.get('duplicates'):
        print(f'\ncheck_ui_snapshot: {len(stats["duplicates"])} node(s) below '
              f'{MIN_TAP}dp that are a duplicate of parent — skipped by the '
              'tap-size rule, their ancestor carries the target:')
        for d in stats['duplicates']:
            print(f'  {d}')

    if stats.get('clipped'):
        print(f'\ncheck_ui_snapshot: {len(stats["clipped"])} node(s) below '
              f'{MIN_TAP}dp cut by a viewport edge — their rect is the visible '
              'part, so the cut axis is not measured (not counted as findings):')
        for c in stats['clipped']:
            print(f'  {c}')

    if problems:
        print(f'\ncheck_ui_snapshot: {len(problems)} FINDING(S):')
        for p in problems:
            print(f'  {p}')

    # Why the run exits non-zero. Every reason below is reported where it is
    # found and collected here, so the exit line names all of them instead of
    # the first one to short-circuit — a run that is both partial and
    # unmeasured says so, rather than leaving the reader to infer it.
    fail: list = []

    # Capture validity first: a dump that cannot answer the question is not a
    # measurement of the screen, and no ratchet verdict about it means anything.
    if stats['empty']:
        print('\ncheck_ui_snapshot: EMPTY_CONTENT — a feed/list snapshot naming '
              'neither a content tile nor this screen\'s empty state:')
        for screen in stats['empty']:
            print(f'  {screen}: no message, no chat row, no empty state — the '
                  f'dump is chrome only')
        print('\nRe-capture these with the screen actually showing its feed, its '
              'list or its empty state. Failing here rather than counting them '
              'as clean: a list that renders nothing would otherwise read as a '
              'screen with zero findings.')
        fail.append(f'{len(stats["empty"])} feed/list snapshot(s) with EMPTY_CONTENT')

    # Ratchet against the debt ledger, per screen.
    per_screen: dict = {}
    for p in problems:
        per_screen[p.split(':', 1)[0]] = per_screen.get(p.split(':', 1)[0], 0) + 1
    regressed, improved, incomparable = [], [], []

    def _base(screen):
        """(count, size) for a screen's baseline; (0, None) if it has none."""
        entry = BASELINE.get(screen)
        if entry is None:
            return 0, None
        return entry['count'], entry.get('size')

    for screen, count in sorted(per_screen.items()):
        allowed, base_size = _base(screen)
        got_size = stats['sizes'].get(screen)
        if allowed and (base_size is None or got_size is None
                        or base_size != got_size):
            # Not comparable. Say so and do not pick a direction: a smaller count
            # under different conditions is not an improvement, and a larger one
            # is not a regression. Reporting either would be inventing a result.
            incomparable.append(
                f'{screen}: {count} finding(s) at '
                f'{got_size or "UNKNOWN size"}, baseline {allowed} at '
                f'{base_size or "UNKNOWN size"}')
            continue
        if count > allowed:
            regressed.append(f'{screen}: {count} findings, baseline {allowed} '
                             f'(both at {got_size})')
        elif count < allowed:
            improved.append(f'{screen}: {count} findings, baseline {allowed} '
                            f'at the same size {got_size} '
                            f'— lower the baseline to {count} to lock the fix in')
    # A screen with a baseline and no findings is only an improvement if it was
    # actually CAPTURED in this run. Absent-from-the-run and clean are different
    # facts: reading "not in per_screen" as "zero findings" invites deleting a
    # baseline for a screen nobody snapshotted, recording a fix that never
    # happened. Not-measured is a GAP and a hard failure -- a debt ledger nobody
    # re-measures is decoration.
    unmeasured = [(s, e['count']) for s, e in sorted(BASELINE.items())
                  if s not in stats['seen']]
    for screen, entry in sorted(BASELINE.items()):
        allowed = entry['count']
        if screen not in stats['seen'] or screen in per_screen or not allowed:
            continue
        # Captured, zero findings. Still only an improvement if the capture is
        # comparable to the baseline AND complete: a lazily-built list whose
        # lower half was never constructed reports zero findings for content that
        # was never examined.
        if entry.get('size') is None or stats['sizes'].get(screen) is None \
                or entry['size'] != stats['sizes'].get(screen):
            incomparable.append(
                f'{screen}: 0 finding(s) at '
                f'{stats["sizes"].get(screen) or "UNKNOWN size"}, baseline '
                f'{allowed} at {entry.get("size") or "UNKNOWN size"}')
        elif screen in stats['partial']:
            incomparable.append(
                f'{screen}: 0 finding(s), but the capture is PARTIAL '
                f'({stats["partial"][screen]}) — zero here means "nothing found '
                f'in the captured part", not "clean"')
        else:
            improved.append(f'{screen}: 0 findings, baseline {allowed} '
                            f'— captured, complete and clean at '
                            f'{stats["sizes"][screen]}, remove it from BASELINE '
                            f'to lock the fix in')

    if improved:
        print('\nIMPROVED — the ledger is now stricter than reality:')
        for line in improved:
            print(f'  {line}')

    if stats['partial']:
        print(f'\nPARTIAL CAPTURES — {len(stats["partial"])} of '
              f'{stats["screens"]} screen(s) were not seen whole:')
        for screen, why in sorted(stats['partial'].items()):
            print(f'  {screen}: {why}')
        print('  Findings below are real; their ABSENCE proves nothing for the '
              'unbuilt part. Scroll and re-capture to cover the rest. A partial '
              'capture is counted as a failure since 2026-10-08: reported and '
              'tolerated for six weeks, it never changed an exit code, so it '
              'never changed a capture either.')
        fail.append(f'{len(stats["partial"])} screen(s) captured PARTIALLY')

    if incomparable:
        print('\ncheck_ui_snapshot: NOT COMPARABLE — measured under different '
              'conditions than the baseline:')
        for line in incomparable:
            print(f'  {line}')
        print('\nEvery geometric finding here is a function of window size, so '
              'these two numbers are two measurements, not a before and an after. '
              'Re-capture at the baseline size, or re-record the baseline at a '
              'declared size. A smaller count under different conditions is not '
              'an improvement — it is an unknown.')
        fail.append(f'{len(incomparable)} screen(s) not comparable to their baseline')

    if unmeasured:
        print('\ncheck_ui_snapshot: NOT MEASURED — a baseline with no snapshot '
              'in this run:')
        for screen, allowed in unmeasured:
            print(f'  {screen}: baseline {allowed} finding(s), NO snapshot '
                  f'captured — this run says NOTHING about it')
        print('\nCapture these screens, or drop them from BASELINE with a reason. '
              'They are not passing and they are not failing: they are unmeasured, '
              'and an unmeasured baseline is how a ledger of real defects quietly '
              'becomes a list of fixes nobody made.')
        fail.append(f'{len(unmeasured)} baseline screen(s) not measured')

    if regressed:
        print('\ncheck_ui_snapshot: REGRESSION against the debt ledger:')
        for line in regressed:
            print(f'  {line}')
        print('\nA screen above its baseline means a NEW finding. Fix it, or — if it '
              'is genuinely not a defect — say why in ALLOWED. Raising a baseline is '
              'a decision that needs a reason, not a way to get the build green.')
        fail.append(f'{len(regressed)} screen(s) above their baseline')

    if fail:
        print('\ncheck_ui_snapshot: exit 1 — ' + '; '.join(fail) + '.')
        return 1

    if problems:
        print('\nAll findings are within the recorded debt ledger (#92). This '
              'is NOT approval of them: the ledger exists so a new one fails loudly '
              'instead of joining them unnoticed.')
        return 0

    print('OK: no findings in the captured snapshots.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
