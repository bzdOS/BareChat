#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for rule 3 of scripts/check_preview_single_path.py: the core may pick a preview from the
page it has just read from the server, and never from the local cache."""
import importlib.util
import os
import pathlib
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location('cpsp', os.path.join(HERE, 'check_preview_single_path.py'))
cpsp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cpsp)

HOME = "pub(crate) fn pick_preview(events: &[Value]) -> Option<LatestEvent> {\n    None\n}\n"

SERVER = """use crate::chat_list::{ChatListModel, pick_preview};
async fn backfill_room(client: &Client) {
    let paged = cache.pagination().run_backwards_once(20).await;
    let preview = pick_preview(&jsons);
}
"""

# a preview chosen from what the cache already holds, with no server read
LOCAL = """async fn fill_from_cache(client: &Client) {
    let events = cache.events().await;
    let preview = pick_preview(&jsons);
}
"""


def faults(files):
    with tempfile.TemporaryDirectory() as d:
        root = pathlib.Path(d)
        for name, text in files.items():
            path = root / cpsp.NATIVE / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding='utf-8')
        return cpsp.native_faults(root)


class T(unittest.TestCase):
    def test_server_page_read_is_allowed(self):
        self.assertEqual(faults({'chat_list.rs': HOME, 'chat_list_hydrate.rs': SERVER}), [])

    def test_local_cache_read_is_refused(self):
        e = faults({'chat_list.rs': HOME, 'chat_list_hydrate.rs': LOCAL})
        self.assertEqual(len(e), 1, e)
        self.assertIn('outside the server page read', e[0])

    def test_server_read_of_another_function_does_not_cover_a_cache_read(self):
        e = faults({'chat_list.rs': HOME, 'chat_list_hydrate.rs': SERVER + LOCAL})
        self.assertTrue(any('outside the server page read' in x for x in e), e)

    def test_call_from_another_file_is_refused(self):
        e = faults({'chat_list.rs': HOME, 'room_json.rs': SERVER})
        self.assertEqual(len(e), 1, e)
        self.assertIn('room_json.rs', e[0])

    def test_old_cache_picker_stays_gone(self):
        e = faults({'chat_list.rs': HOME + 'fn read_local_preview() {}\n'})
        self.assertEqual(len(e), 1, e)


if __name__ == '__main__':
    unittest.main()
