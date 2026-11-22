#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Look for service strings in showcase frames.

Usage: check_frames.py DIR   (PNG files, and/or XML trees from the UI snapshot tool)
PNG: text is read with tesseract; without it, PNG files are reported as
unchecked and the exit code is non-zero. XML: label, value and tooltip
attributes are scanned. Prints one summary line; exit 1 on any finding,
2 if something could not be checked.
"""
import os, re, subprocess, sys
import xml.etree.ElementTree as ET

PATTERNS = [
    ('bc_', re.compile(r'\bbc_\w*', re.I)),
    ('scn-', re.compile(r'\bscn-\S*', re.I)),
    ('hello-from', re.compile(r'hello[- _]from', re.I)),
    ('mxid', re.compile(r'@[\w.=-]+:[\w.-]+')),
    ('identifier', re.compile(r'\b[A-Za-z]+(?:[_-][A-Za-z0-9]+)+\b|\b[A-Za-z]+\d+[A-Za-z0-9]*\b')),
]


def scan(text):
    hits = []
    for name, rx in PATTERNS:
        for m in rx.finditer(text):
            hits.append((name, m.group(0)))
    return hits


def texts_xml(path):
    for el in ET.parse(path).getroot().iter():
        for k in ('label', 'value', 'tooltip'):
            if el.get(k):
                yield el.get(k)


def text_png(path):
    langs = subprocess.run(['tesseract', '--list-langs'], capture_output=True, text=True).stdout
    lang = 'eng+rus' if 'rus' in langs.split() else 'eng'
    r = subprocess.run(['tesseract', path, '-', '-l', lang], capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(r.stderr.strip())
    return r.stdout


def main(argv):
    if len(argv) != 2:
        print('usage: check_frames.py DIR')
        return 2
    files = sorted(f for f in os.listdir(argv[1]) if f.lower().endswith(('.png', '.xml')))
    found, unchecked = [], []
    for f in files:
        p = os.path.join(argv[1], f)
        try:
            if f.lower().endswith('.xml'):
                text = '\n'.join(texts_xml(p))
            else:
                text = text_png(p)
        except (OSError, RuntimeError, ET.ParseError):
            unchecked.append(f)
            continue
        for name, s in scan(text):
            found.append('%s:%s' % (f, s))
    if not files:
        print('FAIL no frames in directory')
        return 2
    if found:
        print('FAIL %d finding(s) in %d frame(s): %s' % (len(found), len(files), ', '.join(found[:10])))
        return 1
    if unchecked:
        print('UNCHECKED %d of %d frame(s): %s' % (len(unchecked), len(files), ', '.join(unchecked)))
        return 2
    print('OK %d frame(s) clean' % len(files))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
