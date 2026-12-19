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
import hashlib, os, re, subprocess, sys, tempfile
import xml.etree.ElementTree as ET

PATTERNS = [
    ('bc_', re.compile(r'\bbc_\w*', re.I)),
    ('scn-', re.compile(r'\bscn-\S*', re.I)),
    ('hello-from', re.compile(r'hello[- _]from', re.I)),
    ('mxid', re.compile(r'@[\w.=-]+:[\w.-]+')),
    ('private-ip', re.compile(
        r'(?<![\d.])(?:10(?:\.\d{1,3}){3}|127(?:\.\d{1,3}){3}|169\.254(?:\.\d{1,3}){2}'
        r'|172\.(?:1[6-9]|2\d|3[01])(?:\.\d{1,3}){2}|192\.168(?:\.\d{1,3}){2})(?!\d|\.\d)')),
    ('unencrypted-room', re.compile(r'not end-to-end encrypted|не защищена сквозным', re.I)),
    ('server.invalid', re.compile(r'server\.invalid', re.I)),
    ('foreign-server', re.compile(r'https?://(?!matrix\.example\.org(?![\w.-]))[^\s/]+', re.I)),
    ('windows-activation', re.compile(r'activate windows|windows activation|активаци[яи] windows', re.I)),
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


def text_png(path, scale=2):
    langs = subprocess.run(['tesseract', '--list-langs'], capture_output=True, text=True).stdout
    lang = 'eng+rus' if 'rus' in langs.split() else 'eng'
    src = path
    tmp = None
    try:
        # small UI text garbles at 1x ("ключ" -> "knio4") and the identifier
        # heuristic then fires on OCR noise of a legitimate string; upscale so
        # the OCR sees the glyphs a human sees -- this only ever reads MORE
        # text, so a real service string cannot pass because of it
        from PIL import Image
        with Image.open(path) as im:
            if im.height < 800:
                big = im.resize((im.width * scale, im.height * scale), Image.LANCZOS)
                fd, tmp = tempfile.mkstemp(suffix='.png')
                os.close(fd)
                big.save(tmp)
                src = tmp
    except ImportError:
        pass
    try:
        r = subprocess.run(['tesseract', src, '-', '-l', lang], capture_output=True, text=True)
    finally:
        if tmp and os.path.exists(tmp):
            os.unlink(tmp)
    if r.returncode != 0:
        raise RuntimeError(r.stderr.strip())
    return r.stdout


def duplicates(paths):
    """Groups of files with byte-identical content (a capture step that changed nothing)."""
    by = {}
    for p in paths:
        with open(p, 'rb') as f:
            by.setdefault(hashlib.sha256(f.read()).hexdigest(), []).append(os.path.basename(p))
    return [g for g in by.values() if len(g) > 1]


def _runs(mask):
    out, c = [], 0
    for v in mask:
        if v:
            c += 1
        elif c:
            out.append(c)
            c = 0
    if c:
        out.append(c)
    return out


def slivers(path, top=220, min_gap=8):
    """Vertical spans of clipped text near the top of a PNG frame.

    A line scrolled off under the app bar shows up as an isolated ink group
    (wide flat gaps above and below) that is either the tips of its
    descenders (a few rows of thin disjoint fragments) or its lower half
    (the group's first row is already dense glyph strokes, close to the
    group's densest row). Whole lines start with light ascender rows;
    rules, borders and button outlines are single wide runs. Neither
    matches. Raises ImportError when PIL/numpy are unavailable.
    """
    import numpy as np
    from PIL import Image

    a = np.asarray(Image.open(path).convert('L')).astype(int)
    h, w = a.shape
    band = a[:, 4:w - 4] if w > 8 else a
    ink = band < 235
    rows = ink.sum(axis=1)
    limit = min(top, h)
    groups, y = [], 0
    while y < limit:
        if rows[y]:
            s = y
            while y < limit and rows[y]:
                y += 1
            groups.append((s, y - 1))
        else:
            y += 1
    hits = []
    for i, (s, e) in enumerate(groups):
        if e >= limit - min_gap:
            continue
        above = s - (groups[i - 1][1] if i else -1) - 1
        below = (groups[i + 1][0] if i + 1 < len(groups) else limit) - e - 1
        if above < min_gap or below < min_gap:
            continue
        gh = e - s + 1
        if gh <= 4:
            r = _runs(ink[s:e + 1].any(axis=0))
            if len(r) >= 2 and sum(r) >= 4 and max(r) <= 14:
                hits.append((s, e))
        else:
            # lower half of a line: dense glyph strokes in the first row
            dense = rows[s:e + 1].max()
            first = _runs(ink[s])
            if (len(first) >= 6 and max(first) <= 14
                    and rows[s] >= 30 and rows[s] >= 0.55 * dense):
                hits.append((s, e))
    return hits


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
        hits = scan(text)
        # the identifier heuristic fires on OCR garble of small UI text ("ключ"
        # read as "knio4"); an identifier hit counts only when a larger-scale
        # OCR shows the same string too -- the precise patterns stand as read
        confirmed = [h for h in hits if h[0] != 'identifier']
        noise = [h for h in hits if h[0] == 'identifier']
        if noise:
            big = {s.casefold() for _, s in scan(text_png(p, scale=3))}
            confirmed += [h for h in noise if h[1].casefold() in big]
        for name, s in confirmed:
            found.append('%s:%s' % (f, s))
        if f.lower().endswith('.xml'):
            continue
        try:
            pixels = slivers(p)
        except ImportError:
            pixels = None
            unchecked.append(f)
        if pixels:
            found.extend('%s:partial-row@y%d' % (f, s) for s, _ in pixels)
    if not files:
        print('FAIL no frames in directory')
        return 2
    dups = duplicates(os.path.join(argv[1], f) for f in files)
    if dups:
        found.extend('duplicate:' + '=='.join(g) for g in dups)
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
