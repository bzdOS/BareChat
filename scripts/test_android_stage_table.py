#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Offline tests of the stage-journal parser and table (no build).

Run: python3 scripts/test_android_stage_table.py
"""
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import android_stage_table as t  # noqa: E402

J1 = '''stage=pub_get started_at=2026-01-01T00:00:00Z duration_s=12
noise line
stage=core_prepare started_at=2026-01-01T00:00:12Z duration_s=3
stage=apk_split_per_abi started_at=2026-01-01T00:00:15Z duration_s=600
stage=core_prepare started_at=2026-01-01T00:10:15Z duration_s=2
stage=deliver started_at=2026-01-01T00:10:17Z duration_s=5
'''
J2 = '''stage=pub_get started_at=2026-01-01T01:00:00Z duration_s=10
stage=apk_split_per_abi started_at=2026-01-01T01:00:10Z duration_s=40
'''


class Parse(unittest.TestCase):
    def test_parse_ignores_noise_and_keeps_order(self):
        rows = t.parse_journal(J1)
        self.assertEqual([r[0] for r in rows], ['pub_get', 'core_prepare',
                                                'apk_split_per_abi', 'core_prepare', 'deliver'])
        self.assertEqual(rows[2], ('apk_split_per_abi', '2026-01-01T00:00:15Z', 600))

    def test_malformed_lines_are_not_counted(self):
        bad = 'stage=x started_at=yesterday duration_s=5\nstage=y started_at=2026-01-01T00:00:00Z duration_s=-1\n'
        self.assertEqual(t.parse_journal(bad), [])

    def test_repeated_stage_is_summed(self):
        self.assertEqual(t.per_stage(t.parse_journal(J1))['core_prepare'], 5)

    def test_table_columns_and_missing_cell(self):
        out = t.render([t.per_stage(t.parse_journal(J1)), t.per_stage(t.parse_journal(J2))], [700, 55])
        lines = out.splitlines()
        self.assertTrue(lines[0].split() == ['stage', 'build', '1', 'build', '2'])
        row = [l for l in lines if l.startswith('deliver')][0].split()
        self.assertEqual(row, ['deliver', '5', '-'])
        self.assertEqual([l for l in lines if l.startswith('apk_split')][0].split()[1:], ['600', '40'])
        self.assertEqual([l for l in lines if l.startswith('total (stages)')][0].split()[-2:], ['622', '50'])
        self.assertEqual([l for l in lines if l.startswith('total (wall)')][0].split()[-2:], ['700', '55'])


class Judge(unittest.TestCase):
    GOOD = (['a', 'a', 'b'], [True] * 3, [False, False, True])

    def test_good_run_passes(self):
        self.assertEqual(t.judge(*self.GOOD), (True, []))

    def test_each_defect_fails(self):
        shas, ids, pr = self.GOOD
        cases = {
            'rebuilt without changes': (['a', 'c', 'b'], ids, pr),
            'edit not in the apk': (['a', 'a', 'a'], ids, pr),
            'build id missing': (shas, [True, False, True], pr),
            'marker not in build 3': (shas, ids, [False, False, False]),
            'marker in unedited build': (shas, ids, [True, False, True]),
            'missing hash': (['a', 'a', ''], ids, pr),
        }
        for name, args in cases.items():
            ok, why = t.judge(*args)
            self.assertFalse(ok, name)
            self.assertTrue(why, name)


class Cli(unittest.TestCase):
    def run_cli(self, *texts, extra=()):
        with tempfile.TemporaryDirectory() as d:
            paths = []
            for i, x in enumerate(texts):
                p = os.path.join(d, 'j%d' % i)
                if x is not None:
                    with open(p, 'w') as fh:
                        fh.write(x)
                paths.append(p)
            return subprocess.run([sys.executable, os.path.join(HERE, 'android_stage_table.py'),
                                   *paths, *extra], capture_output=True, text=True)

    def test_three_builds_one_result_line(self):
        r = self.run_cli(J1, J2, J2)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual([l for l in r.stdout.splitlines() if l.startswith('RESULT')],
                         ['RESULT: stage totals per build (s): 622 / 50 / 50'])

    def test_judge_cli_exit_codes(self):
        cli = os.path.join(HERE, 'android_stage_table.py')
        ok = subprocess.run([sys.executable, cli, '--judge', 'a,a,b', '1,1,1', '0,0,1'],
                            capture_output=True, text=True)
        bad = subprocess.run([sys.executable, cli, '--judge', 'a,a,a', '1,1,1', '0,0,1'],
                             capture_output=True, text=True)
        self.assertEqual((ok.returncode, ok.stdout.strip()), (0, 'VERDICT: PASS'))
        self.assertEqual(bad.returncode, 1)
        self.assertIn('same libapp.so', bad.stdout)

    def test_missing_or_empty_journal_fails_loudly(self):
        for bad in (None, 'nothing useful\n'):
            r = self.run_cli(J1, bad)
            self.assertEqual(r.returncode, 1)
            self.assertIn('no stage lines for build(s) 2', r.stdout)


class CheckScript(unittest.TestCase):
    def test_refuses_dirty_probe_file_and_leaves_it(self):
        with tempfile.TemporaryDirectory() as d:
            def g(*a):
                subprocess.run(['git', '-c', 'user.name=t', '-c', 'user.email=t@t', *a],
                               cwd=d, check=True, capture_output=True)
            g('init', '-q')
            os.makedirs(os.path.join(d, 'lib'))
            with open(os.path.join(d, 'lib', 'main.dart'), 'w') as fh:
                fh.write('a\n')
            g('add', '.')
            g('commit', '-q', '-m', 'x')
            with open(os.path.join(d, 'lib', 'main.dart'), 'w') as fh:
                fh.write('mine\n')
            r = subprocess.run(['bash', os.path.join(HERE, 'android_incremental_check.sh')],
                               env={**os.environ, 'BARECHAT_CHECK_TREE': d},
                               capture_output=True, text=True)
            self.assertEqual(r.returncode, 2, r.stderr)
            with open(os.path.join(d, 'lib', 'main.dart')) as fh:
                self.assertEqual(fh.read(), 'mine\n')


if __name__ == '__main__':
    unittest.main()
