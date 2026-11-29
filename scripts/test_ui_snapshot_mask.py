# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""The snapshot mask is one https address, same for every platform."""
import os, subprocess, sys, unittest
HERE = os.path.dirname(os.path.abspath(__file__))
CODE = ("import os,sys; sys.path.insert(0, %r); import ui_snapshot as u; "
        "print(u.SERVER_MASK); print(u._mask('Сервер: ' + os.environ['LIVE'] + '/'))") % HERE


def run(**env):
    e = {k: v for k, v in os.environ.items() if not k.startswith('SNAPSHOT_')}
    e.update(env)
    return subprocess.run([sys.executable, '-c', CODE], capture_output=True, text=True, env=e).stdout.splitlines()


# The writer path itself, not just _mask: a node carrying the signed-in account's
# mxid label and its display-name value must be written with the placeholder pair.
WRITE_CODE = ("import os,sys,xml.etree.ElementTree as ET; sys.path.insert(0, %r); import ui_snapshot as u; "
              "tree = u.to_xml('settings', {'nodes': ["
              "{'id': 1, 'depth': 0, 'label': 'Скопировать ID пользователя: @snap_user7:localhost'}, "
              "{'id': 2, 'depth': 1, 'parent': 1, 'value': 'snap_user7'}]}); "
              "ET.indent(tree, space='  '); "
              "ET.ElementTree(tree).write(sys.argv[1], encoding='utf-8', xml_declaration=True)") % HERE


def write_snapshot_xml(**env):
    import tempfile
    e = {k: v for k, v in os.environ.items() if not k.startswith('SNAPSHOT_')}
    e.update(env)
    fd, path = tempfile.mkstemp(suffix='.xml'); os.close(fd)
    r = subprocess.run([sys.executable, '-c', WRITE_CODE, path], capture_output=True, text=True, env=e)
    if r.returncode != 0:
        raise AssertionError(r.stderr)
    with open(path, encoding='utf-8') as f:
        xml = f.read()
    os.unlink(path)
    return xml


class AnonAccountTest(unittest.TestCase):
    def test_writer_replaces_signed_in_account_with_placeholders(self):
        xml = write_snapshot_xml(SNAPSHOT_ANON_USER='@snap_user7:localhost', SNAPSHOT_ANON_NAME='snap_user7')
        self.assertNotIn('snap_user7', xml)
        self.assertIn('@snapshot-user:example.org', xml)
        self.assertIn('Snapshot User', xml)


class MaskTest(unittest.TestCase):
    def test_default_is_neutral_https_and_masks_live(self):
        mask, line = run(LIVE='http://stand.test:8448', SNAPSHOT_SERVER_URL='http://stand.test:8448')
        self.assertEqual(mask, 'https://matrix.example.org')
        self.assertEqual(line, 'Сервер: https://matrix.example.org/')

    def test_env_overrides(self):
        self.assertEqual(run(LIVE='http://a.test', SNAPSHOT_DISPLAY_URL='https://x.example')[0], 'https://x.example')


if __name__ == '__main__':
    unittest.main()
