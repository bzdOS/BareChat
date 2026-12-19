#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Fixture tests for check_ui_snapshot.py — the capture-honesty rules.

Two ways a snapshot can be honest-looking and still say nothing:

* EMPTY_CONTENT: a feed/list dump with no content tile and no empty state.
  Nothing about a chrome-only frame looks wrong to a reviewer running the gate
  by hand — `rc=0` is the whole failure mode, and a list that renders nothing
  would read as "zero findings".
* PARTIAL: the deepest node's bottom falls below 90% of the window height,
  i.e. the semantics tree was truncated before it could fill the screen.
  Content below that line is uncaptured, so the absence of findings there
  proves nothing. Scroll-offer (scrollUp/scrollDown) alone is NOT the
  criterion: a viewport at the top of its content reports both directions,
  which every scrollable screen does. It was reported from 2026-08-27 and
  counted as a failure starting 2026-10-08.

Each rule has its own fixture directory under scripts/testdata/ — one file per
directory, named for the screen it is: check_screen reads the screen name off
the path, and EMPTY_CONTENT only asks that question of feed/list screens. The
files are copied into a temp directory with capturedAt re-stamped to now before
the gate sees them, because the staleness rule is about real captures and
would otherwise eventually judge these inputs to the check.

The duplicate-of-parent exemption of the tap-size rule has the same shape from
the other side: a merged parent republishes the child's label and actions on
both nodes, so the child may measure below MIN_TAP while the ancestor is the
target a finger reaches. The fixture carries one such child (skipped and
marked) and two that only look like one — a label the ancestor does not
contain, and an action outside the ancestor's set — both of which must stay
findings.

The third test pins the acceptance criterion on the committed snapshots: the new
rules must add no findings beyond the 8 already there.

Run: python3 scripts/test_check_ui_snapshot.py
"""

from __future__ import annotations

import datetime
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent
GATE = HERE / 'check_ui_snapshot.py'
TESTDATA = HERE / 'testdata'
EMPTY_DIR = TESTDATA / 'empty_content'
PARTIAL_DIR = TESTDATA / 'partial_capture'
DUP_DIR = TESTDATA / 'duplicate_of_parent'
MSG_DIR = TESTDATA / 'message_without_options'
CAPTION_DIR = TESTDATA / 'chrome_with_caption'
CLIP_DIR = TESTDATA / 'clipped_by_edge'
SNAPSHOTS = REPO / 'ui-snapshots'

# Findings on the committed snapshots. Re-counted after f51740e8 (2026-11)
# retook the Linux snapshots at 1280x800, dpr 1.0, ru_RU: they now carry 3
# findings (2 tooltip-only nodes on chat_list, 1 undersized tap target on
# timeline); the android snapshots carry none. The earlier 18 was the count of
# the 2026-10-15 android re-capture (853.3x533.3) that those snapshots replaced.
# Update only together with a re-capture that changes what the ledger counts,
# and never to make a rule go quiet.
RECORDED_FINDINGS = 3

sys.path.insert(0, str(HERE))
import check_ui_snapshot as gate  # noqa: E402


def gate_run(snap_dir: Path) -> tuple[int, str]:
    """Run the gate as CI does, on one directory of snapshots."""
    proc = subprocess.run(
        [sys.executable, str(GATE), '--snap-dir', str(snap_dir)],
        capture_output=True, text=True, cwd=str(REPO), timeout=120)
    return proc.returncode, proc.stdout + proc.stderr


def restamped_copy(snap_dir: Path) -> str:
    """The fixture files in a temp directory, capturedAt set to now, buildId to
    the base this checkout stands on.

    Restamped because both provenance rules are about real captures and would
    otherwise judge these inputs to the check: staleness by the capture time,
    and the buildId rule by the build the snapshot names. Each test below is
    about one other rule, so the provenance has to be right for it to be seen.
    """
    now = datetime.datetime.now().replace(microsecond=0).isoformat()
    stamp = base_build_id()
    tmp = Path(tempfile.mkdtemp(prefix='ui-snap-fixture-'))
    for xml in sorted(snap_dir.glob('*.xml')):
        text = xml.read_text(encoding='utf-8')
        text = re.sub(r'capturedAt="[^"]*"',
                      f'capturedAt="{now}"', text, count=1)
        text = re.sub(r'buildId="[^"]*"',
                      f'buildId="{stamp}"', text, count=1)
        (tmp / xml.name).write_text(text, encoding='utf-8')
    return str(tmp)


def base_build_id() -> str:
    """The buildId a capture on this checkout's base would stamp (short sha)."""
    base, ref = gate.snapshot_base(str(REPO))
    if base is None:
        raise unittest.SkipTest(f'no base to stamp fixtures with: {ref}')
    out = subprocess.run(['git', '-C', str(REPO), 'rev-parse', '--short', base],
                         capture_output=True, text=True, timeout=20)
    return out.stdout.strip()


def findings_in(output: str) -> list:
    """The FINDING(S) block — the debt ledger's count, and nothing else."""
    lines = output.splitlines()
    for i, line in enumerate(lines):
        if 'FINDING(S):' in line:
            block = []
            for following in lines[i + 1:]:
                if following.startswith('  '):
                    block.append(following.strip())
                elif not block:
                    continue
                else:
                    break
            return block
    return []


def check(fixture_dir: Path, screen: str) -> tuple:
    """check_screen on one fixture: (problems, stats)."""
    problems: list = []
    stats = {'screens': 0, 'nodes': 0, 'offscreen': 0, 'maybe_hardcoded': [],
             'seen': set(), 'sizes': {}, 'partial': {}, 'empty': []}
    gate.check_screen(str(fixture_dir / f'{screen}.xml'), set(), problems, stats)
    return problems, stats


class EmptyFeedListIsRejected(unittest.TestCase):
    def test_check_screen_flags_it(self):
        problems, stats = check(EMPTY_DIR, 'chat_view-android')
        self.assertEqual(stats['empty'], ['chat_view-android'])
        self.assertTrue(any('EMPTY_CONTENT' in p for p in problems),
                        f'EMPTY_CONTENT not reported: {problems}')

    def test_gate_exits_non_zero_with_empty_content(self):
        rc, out = gate_run(Path(restamped_copy(EMPTY_DIR)))
        self.assertNotEqual(rc, 0, f'a chrome-only feed dump passed:\n{out}')
        self.assertIn('EMPTY_CONTENT', out)
        self.assertIn('chat_view-android', out)
        self.assertIn('EMPTY_CONTENT', self._exit_line(out))

    @staticmethod
    def _exit_line(output: str) -> str:
        return next((l for l in output.splitlines()
                     if l.startswith('check_ui_snapshot: exit ')), '')


class MessageRowsWithoutOptionsButtonAreContent(unittest.TestCase):
    """task 1049: an Android chat with messages is not 'chrome only'."""

    def test_messages_without_options_tooltip_are_content(self):
        problems, stats = check(MSG_DIR, 'chat_view-android')
        self.assertEqual(stats['empty'], [], f'a populated chat read as empty: {problems}')
        self.assertFalse(any('EMPTY_CONTENT' in p for p in problems))

    def test_gate_does_not_report_empty_content(self):
        _, out = gate_run(Path(restamped_copy(MSG_DIR)))
        self.assertNotIn('EMPTY_CONTENT', out)

    def test_lone_caption_is_still_chrome(self):
        problems, stats = check(CAPTION_DIR, 'chat_view-android')
        self.assertEqual(stats['empty'], ['chat_view-android'])
        self.assertTrue(any('EMPTY_CONTENT' in p for p in problems))


class LocalisedTimestampLineIsAMessage(unittest.TestCase):
    """A ru message node is 'Сообщение 1' + 'Получено <time>', not 'Received'."""

    def _feed(self, label_nodes: str) -> Path:
        tmp = Path(tempfile.mkdtemp(prefix='ui-snap-l10n-'))
        (tmp / 'chat_view-android.xml').write_text(
            "<?xml version='1.0' encoding='utf-8'?>\n"
            '<screen name="chat_view-android" buildId="fixture" '
            'capturedAt="2026-11-15T08:00:00" nodeCount="3" windowW="853.3" '
            'windowH="533.3" devicePixelRatio="1.5">\n'
            '  <node id="4" depth="1" rect="0.0,0.0,1280.0,72.0" w="1280.0" '
            'h="72.0" label="Назад" actions="tap,focus" flags="button,header" />\n'
            + label_nodes +
            '  <node id="6" depth="2" rect="0.0,700.0,1120.0,800.0" w="1120.0" '
            'h="100.0" label="Сообщение" actions="tap,focus" flags="textField" />\n'
            '</screen>\n', encoding='utf-8')
        return tmp

    def test_ru_timestamp_line_is_content(self):
        d = self._feed('  <node id="8" depth="2" rect="0.0,200.0,1280.0,600.0" '
                       'w="1280.0" h="400.0" label="Сообщение 1&#10;Получено '
                       '15 нояб., 07:51" />\n')
        problems, stats = check(d, 'chat_view-android')
        self.assertEqual(stats['empty'], [], f'ru message read as empty: {problems}')

    def test_chrome_only_feed_is_still_empty(self):
        d = self._feed('')
        problems, stats = check(d, 'chat_view-android')
        self.assertEqual(stats['empty'], ['chat_view-android'])
        self.assertTrue(any('EMPTY_CONTENT' in p for p in problems))


class ClippedRectIsNotMeasuredAsATarget(unittest.TestCase):
    """task 1050: a node cut by a viewport edge is a sliver, not a control."""

    def _flagged(self):
        problems, stats = check(CLIP_DIR, 'form-android')
        return problems, stats

    def test_cut_nodes_are_not_findings_and_are_reported(self):
        problems, stats = self._flagged()
        for nid in (4, 6):
            self.assertFalse(any(f'node {nid} ' in p for p in problems),
                             f'node {nid} (cut by an edge) became a finding: {problems}')
        clipped = ' | '.join(stats.get('clipped', []))
        self.assertIn('node 4 ', clipped)
        self.assertIn('node 6 ', clipped)

    def test_small_nodes_not_cut_stay_findings(self):
        problems, _ = self._flagged()
        for nid, why in ((8, 'wholly inside the window'),
                         (10, 'at the window top: layout origin, not a cut'),
                         (12, 'cut on h but its uncut width is 16dp')):
            self.assertTrue(any(f'node {nid} ' in p for p in problems),
                            f'node {nid} ({why}) was dropped: {problems}')


class PartialCaptureIsRejected(unittest.TestCase):
    def test_check_screen_counts_it_without_a_ratchet_finding(self):
        problems, stats = check(PARTIAL_DIR, 'chat_view-android')
        self.assertIn('chat_view-android', stats['partial'])
        # PARTIAL is a property of the capture, not a defect of the screen: it
        # must fail the run without inflating the debt ledger's count.
        self.assertEqual(problems, [], f'unexpected findings: {problems}')

    def test_gate_exits_non_zero_with_partial(self):
        rc, out = gate_run(Path(restamped_copy(PARTIAL_DIR)))
        self.assertNotEqual(rc, 0, f'a partial capture passed:\n{out}')
        self.assertIn('PARTIAL CAPTURES', out)
        self.assertIn('chat_view-android: deepest node bottom', out)
        self.assertIn('PARTIALLY', next(
            (l for l in out.splitlines()
             if l.startswith('check_ui_snapshot: exit ')), ''))
        # This fixture carries a message tile, so the other new rule stays
        # silent: the two rules answer different questions.
        self.assertNotIn('EMPTY_CONTENT', out)


class DuplicateOfParentIsNotAFinding(unittest.TestCase):
    """The tap-size exemption: skipped when truly a duplicate, kept otherwise."""

    def test_duplicate_is_skipped_and_marked(self):
        problems, stats = check(DUP_DIR, 'toggle_panel-android')
        self.assertFalse(
            any('node 3 ' in p for p in problems),
            f'the duplicate of its actionable ancestor became a finding:\n'
            f'{problems}')
        dups = stats.get('duplicates', [])
        self.assertEqual(len(dups), 1, f'expected one marked duplicate: {dups}')
        self.assertIn('duplicate of parent', dups[0])
        self.assertIn('node 3', dups[0])
        self.assertIn('node 2', dups[0], 'the ancestor is not named: ' + dups[0])

    def test_non_duplicates_stay_findings(self):
        rc, out = gate_run(Path(restamped_copy(DUP_DIR)))
        self.assertNotEqual(rc, 0, f'two real tap-size findings passed:\n{out}')
        self.assertTrue(
            any('duplicate of parent' in line and 'node 3' in line
                for line in out.splitlines()),
            f'the skipped duplicate is not marked in the output:\n{out}')
        block = findings_in(out)
        self.assertTrue(any('node 5' in f for f in block),
                        f'label the ancestor does not contain was dropped:\n{out}')
        self.assertTrue(any('node 7' in f for f in block),
                        f'action outside the ancestor set was dropped:\n{out}')
        self.assertFalse(any('node 3 ' in f for f in block),
                         f'the duplicate was counted as a finding:\n{out}')


# START_BUILD_ID_MUST_NAME_THE_BASE
# purpose: Tests of the buildId rule in check_ui_snapshot.py.
# intent: A snapshot captured from another commit must be refused even when
#   its capturedAt is fresh, because a fresh capture time is exactly what hid
#   an old build on 2026-12-19.
# context: Each case builds its own temporary git repository; run with
#   python3 scripts/test_check_ui_snapshot.py.
# END_BUILD_ID_MUST_NAME_THE_BASE
class BuildIdMustNameTheBase(unittest.TestCase):
    """A snapshot captured from another commit is not evidence about this one.

    Each fixture is its own git repository and is freshly captured
    (capturedAt now), so the staleness rule is silent and only the buildId can
    make the gate fail. That is exactly how the 2026-12-19 set passed while
    describing 20d31687 on a branch standing on 791edb98: capturedAt was the
    capture time, so it looked fresh.
    """

    def _repo(self, build_id) -> tuple:
        """(repo, base sha) with one fresh android snapshot committed above base.

        build_id is a string, None for no attribute at all, or a callable that
        gets the base's short sha and returns the id to stamp.
        """
        repo = Path(tempfile.mkdtemp(prefix='ui-snap-buildid-'))

        def g(*args):
            return subprocess.run(['git', '-C', str(repo), *args], check=True,
                                  capture_output=True, text=True,
                                  timeout=60).stdout.strip()

        g('init', '-q')
        g('config', 'user.name', 'fixture')
        g('config', 'user.email', 'fixture@example.invalid')
        (repo / 'base.txt').write_text('base\n', encoding='utf-8')
        g('add', 'base.txt')
        g('commit', '-qm', 'base')
        base = g('rev-parse', 'HEAD')
        g('update-ref', 'refs/remotes/origin/integration/trunk', base)
        short = g('rev-parse', '--short', base)
        if callable(build_id):
            build_id = build_id(short)
        snaps = repo / 'snapshots'
        snaps.mkdir()
        now = datetime.datetime.now().replace(microsecond=0).isoformat()
        attr = '' if build_id is None else f' buildId="{build_id}"'
        (snaps / 'login-android.xml').write_text(
            "<?xml version='1.0' encoding='utf-8'?>\n"
            f'<screen name="login-android"{attr} capturedAt="{now}" '
            'nodeCount="1" windowW="400.0" windowH="400.0" '
            'devicePixelRatio="1.0">\n'
            '  <node id="1" depth="1" rect="0.0,0.0,400.0,400.0" w="400.0" '
            'h="400.0" label="Hi" />\n'
            '</screen>\n', encoding='utf-8')
        g('add', 'snapshots')
        g('commit', '-qm', 'snapshots')
        return repo, base

    def test_matching_build_id_passes(self):
        repo, _ = self._repo(lambda short: short)
        rc, out = gate_run(repo / 'snapshots')
        # The run may still exit 1 for reasons unrelated to this rule (a
        # one-screen fixture leaves baseline screens unmeasured); the buildId
        # must not be one of them.
        self.assertNotEqual(rc, 2, f'a snapshot of the base was refused:\n{out}')
        self.assertNotIn('BUILD ID', out)

    def test_a_build_from_another_commit_is_refused(self):
        repo, base = self._repo(
            lambda short: short[:-1] + ('0' if short[-1] != '0' else '1'))
        rc, out = gate_run(repo / 'snapshots')
        self.assertEqual(rc, 2, f'an old build passed:\n{out}')
        self.assertIn('BUILD ID MISMATCH', out)
        self.assertIn('login-android', out)
        self.assertIn(base, out, 'the expected base is not named')
        self.assertIn('buildId=', out)

    def test_missing_or_unknown_build_id_is_refused(self):
        for build_id in (None, 'unknown'):
            with self.subTest(build_id=build_id):
                repo, _ = self._repo(build_id)
                rc, out = gate_run(repo / 'snapshots')
                self.assertEqual(rc, 2, f'buildId={build_id} passed:\n{out}')
                self.assertIn('no buildId', out)


class CommittedSnapshotsGainNoFindings(unittest.TestCase):
    def test_new_rules_add_no_findings(self):
        # A re-stamped copy: the provenance rules judge the live set separately
        # (it is STALE on this tip, which is a fact about the snapshots, not
        # about the rules this test pins).
        rc, out = gate_run(Path(restamped_copy(SNAPSHOTS)))
        self.assertIn(rc, (0, 1), f'gate crashed or went stale:\n{out}')
        self.assertNotIn('EMPTY_CONTENT', out,
                         'EMPTY_CONTENT fired on a committed snapshot')
        block = findings_in(out)
        self.assertEqual(
            len(block), RECORDED_FINDINGS,
            'the committed snapshots changed finding count:\n' + '\n'.join(block))


if __name__ == '__main__':
    unittest.main()
