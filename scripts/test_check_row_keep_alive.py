#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""check_row_keep_alive.py is red on a list that keeps its rows."""

import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from check_row_keep_alive import violations  # noqa: E402

OFF = 'addAutomaticKeepAlives: false, '


def found(text):
    root = Path(tempfile.mkdtemp())
    path = root / 'lib/a.dart'
    path.parent.mkdir(parents=True)
    path.write_text(text, encoding='utf-8')
    return violations(root)


class Check(unittest.TestCase):
    def test_a_list_made_from_data_says_it(self):
        for name in ['ListView.builder', 'ListView.separated', 'GridView.builder', 'SliverList.builder',
                     'SliverGrid.builder', 'SliverChildBuilderDelegate']:
            self.assertTrue(found(f'x = {name}(itemBuilder: (c, i) => rows[i]);'), name)
            self.assertEqual(found(f'x = {name}({OFF}itemBuilder: (c, i) => rows[i]);'), [], name)

    def test_children_made_in_a_loop_count_too(self):
        for rows in ['[\n for (final r in rows) row(r)]', 'rows.map(row).toList()']:
            self.assertTrue(found(f'x = ListView(children: {rows});'), rows)
            self.assertEqual(found(f'x = ListView({OFF}children: {rows});'), [], rows)

    def test_a_form_keeps_the_default(self):
        self.assertEqual(found('x = ListView(children: [TextField(), Text(a)]);'), [])

    def test_a_list_inside_does_not_answer_for_the_outer_one(self):
        self.assertEqual(len(found(
            f'x = ListView.builder(itemBuilder: (c, i) => ListView.builder({OFF}itemBuilder: b));')), 1)

    def test_a_list_ordered_by_hand_wraps_its_rows(self):
        self.assertTrue(found('x = ReorderableListView(children: [row(1)]);'))
        self.assertEqual(found('x = ReorderableListView(children: [BCUnkeptRow(key: k, child: row(1))]);'), [])

    def test_no_row_asks_to_be_kept(self):
        self.assertTrue(found('class S extends State<W> with AutomaticKeepAliveClientMixin<W> {}'))


if __name__ == '__main__':
    unittest.main()
