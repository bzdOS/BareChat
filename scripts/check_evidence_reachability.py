#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Flag requirement evidence that cites a symbol with no apparent caller.

T0.2, seam 3 (the valuable one, per its own task description) of the
"plumbed but not reached" family check_backend_reachability.py started —
see that file's docstring for the REQ-MISC-024 bug that started this, and
check_settings_reachability.py / check_route_reachability.py for the other
two seams. 331 requirements in requirements/audit/*.xml carry VERDICT=
"implemented" on the strength of `<evidence>` prose citing files, line
ranges, and function/method names. "The code exists at that file:line" and
"a user's action reaches that code" are different claims — REQ-MISC-024 is
proof the gap between them hides real bugs, and REQ-MEDIA-034/REQ-THEME-017
in lib/config/routes.dart (see check_route_reachability.py) are proof the
same gap has already produced fully-implemented, fully-cited, completely
unreachable screens in THIS codebase specifically.

Scope and honesty about precision
------------------------------------
Evidence is prose written by an auditing agent, not structured data — there
is no schema for "the symbol this evidence is really about." This script
extracts a best-effort symbol name from the text immediately surrounding
each `lib/**.dart:LINE` citation (a name in parens right after the citation,
a name in backticks right before or shortly after it, or a bare `name()`
right after it — see extract_symbols) and reports every symbol that appears
on only ONE line anywhere in lib/ — i.e. its own declaration and nothing
else: no call, no tear-off (`onPressed: _verifyDevice`), no property read
(`.filteredEvents`), no bare reference at all. This is deliberately the
LOOSEST signal that still catches something (see below for why), and it is
still narrow:

  * Rust (native/**.rs) and test-only citations are IGNORED — this checker
    is specifically about UI reachability, not "does compiled code exist"
    or "does a test cover it" (a different, already-covered question; see
    scripts/req_coverage.py).
  * A first draft of this checker required a literal `name(` call site and
    was nearly useless: on this project's first run its top ~13 findings
    were hand-checked and every single one was a false positive from a
    tear-off, a getter, or a bare variable reference — real, reachable
    Dart code this project uses constantly. Loosening the signal to "does
    this bare word appear on a second line anywhere" fixed that class of
    false positive; see the T0.2 report for the post-loosening sample.
  * Evidence prose that never puts a recognizable symbol name next to its
    file:line citation (plain narrative, e.g. "see the section above")
    yields no candidate at all for that citation — silently skipped, not
    reported as a finding.
  * A symbol whose name collides with a common word extracted from
    unrelated prose (looks_like_symbol's job is to filter these, but it is
    a heuristic, not a parser) can still slip through as a bogus finding.

This means every finding below is a LEAD, not a verdict: reviewable, not
provably correct. Hand-verify before trusting a single one. See this
checker's own commit message / the T0.2 report for how many of its first-run
findings were hand-checked and how many held up.

History: why this ended up wired into scripts/ci.sh after all
------------------------------------------------------------------
Per this project's own rule, a checker does not land in CI while it is red
on findings nobody has triaged — that teaches people to ignore it. This
script's FIRST draft (requiring a literal `name(` call site as the
reachability signal) was exactly that: 40 findings, and a hand-checked
sample of the first 13 were ALL false positives — real, reachable Dart code
referenced only via a tear-off, a getter, or a bare variable, none of which
look like a call. Loosening the signal (see the block comment above
`line_hits` in main()) dropped that to 2, of which one was a second false
positive (a dropdown option label, "Silent", extracted as if it were a
symbol — fixed by tightening looks_like_symbol) and the other was a REAL,
useful finding: REQ-MISC-005's evidence in requirements/audit/other.xml
cited `_maybeScrollToInitialEvent`/`BCChatView.initialScrollToEventId`,
neither of which exist any more — both were renamed (to
`_maybeJumpToNotificationEvent`/`initialEventId`) after the audit was
written. The functionality itself was never missing, only the evidence had
gone stale; the citation has been corrected in that file as part of this
change. With that finding resolved, this script is green and wired into
ci.sh below. If a future change makes it noisy again, pull it back out
rather than letting it cry wolf — same rule as every other checker here.

Usage: python3 scripts/check_evidence_reachability.py [--limit N]
Exit 0 = no unexplained findings (either none were found, or every one is in
         ALLOWED with a reason).
Exit 1 = at least one finding nobody has looked at yet.
Exit 2 = parsed zero citations/symbols — extraction has drifted from the
         evidence prose style. Failing loudly rather than a vacuous pass.
"""
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
AUDIT_GLOB = os.path.join(ROOT, 'requirements/audit/*.xml')
LIB = os.path.join(ROOT, 'lib')

REQ_BLOCK_RE = re.compile(
    r'<(\w+)\s+ID="(REQ-[A-Z0-9-]+)"\s+VERDICT="implemented">(.*?)</\1>',
    re.S,
)
EVIDENCE_RE = re.compile(r'<evidence>(.*?)</evidence>', re.S)
CITATION_RE = re.compile(r'\b(lib/[\w./-]+\.dart):(\d+)(?:-(\d+))?')

# (req_id, symbol) -> concrete reason. Never "not used" — say what the
# citation actually turned out to be and why it's fine to leave alone.
ALLOWED = {}

IDENT_RE = re.compile(r'^[A-Za-z_][A-Za-z0-9_]*$')
# Words too generic/short to trust as a real symbol name even if they show
# up snake_case-looking or camelCase-looking next to a citation.
STOPWORDS = {'the', 'and', 'for', 'not', 'see', 'this', 'that', 'with', 'from'}


def looks_like_symbol(tok: str) -> bool:
    tok = tok.strip().rstrip('()')
    if '.' in tok:
        tok = tok.rsplit('.', 1)[-1]
    if not IDENT_RE.match(tok):
        return False
    if tok.lower() in STOPWORDS:
        return False
    # Require some signal this is a real identifier, not a plain English
    # word that happens to be capitalized and alone in parens (e.g. one of
    # three dropdown option labels like "(DropdownButton: Default/Chime/
    # Silent)" — "Silent" alone is Titlecase, not camelCase, and was a
    # false positive here before this check existed): a literal underscore,
    # a genuine internal lower-to-upper transition (true camelCase/PascalCase,
    # not just "one capital letter then all lowercase"), or an ALL-CAPS
    # constant of 3+ letters.
    has_camel_transition = re.search(r'[a-z][A-Z]', tok) is not None
    is_shouty_constant = tok.isupper() and len(tok) >= 3
    return '_' in tok or has_camel_transition or is_shouty_constant


def clean_symbol(tok: str) -> str:
    tok = tok.strip().rstrip('()')
    if '.' in tok:
        tok = tok.rsplit('.', 1)[-1]
    return tok


AFTER_PAREN_RE = re.compile(r'^\s*\(([^)]{1,80})\)')
AFTER_BARE_CALL_RE = re.compile(r'^\s*([A-Za-z_][A-Za-z0-9_]*)\(\)')
AFTER_BACKTICK_RE = re.compile(r'^[,\s]{0,4}`([A-Za-z_][\w.]{2,60})`')
BEFORE_BACKTICK_RE = re.compile(r'`([A-Za-z_][\w.]{2,60})`\s*\($')


def extract_symbols(text: str, start: int, end: int) -> list:
    before = text[max(0, start - 60):start]
    after = text[end:end + 80]

    m = AFTER_PAREN_RE.match(after)
    if m:
        parts = re.split(r'[/,]', m.group(1))
        return [clean_symbol(p) for p in parts if looks_like_symbol(p)]

    m = BEFORE_BACKTICK_RE.search(before)
    if m and looks_like_symbol(m.group(1)):
        return [clean_symbol(m.group(1))]

    m = AFTER_BARE_CALL_RE.match(after)
    if m and looks_like_symbol(m.group(1)):
        return [clean_symbol(m.group(1))]

    m = AFTER_BACKTICK_RE.match(after)
    if m and looks_like_symbol(m.group(1)):
        return [clean_symbol(m.group(1))]

    return []


def dart_sources() -> list:
    out = []
    for dirpath, _, filenames in os.walk(LIB):
        for name in filenames:
            if name.endswith('.dart'):
                out.append(os.path.join(dirpath, name))
    return out




def main() -> int:
    limit = None
    if '--limit' in sys.argv:
        limit = int(sys.argv[sys.argv.index('--limit') + 1])

    audit_files = sorted(glob.glob(AUDIT_GLOB))
    if not audit_files:
        print('check_evidence_reachability: found 0 files matching '
              f'{os.path.relpath(AUDIT_GLOB, ROOT)} — path has drifted. '
              'Failing loudly rather than reporting a vacuous pass.')
        return 2

    # citation key (req_id, file, line) -> list of candidate symbols
    citations = []
    for path in audit_files:
        with open(path) as fh:
            text = fh.read()
        for bm in REQ_BLOCK_RE.finditer(text):
            req_id, block = bm.group(2), bm.group(3)
            for em in EVIDENCE_RE.finditer(block):
                ev = em.group(1)
                for cm in CITATION_RE.finditer(ev):
                    file_path, line = cm.group(1), cm.group(2)
                    syms = extract_symbols(ev, cm.start(), cm.end())
                    for s in syms:
                        citations.append((req_id, file_path, line, s))

    if not citations:
        print('check_evidence_reachability: extracted 0 candidate symbols '
              'from any evidence citation across all audit files — the '
              'extraction regexes have probably drifted from the evidence '
              'prose style. Failing loudly rather than reporting a vacuous '
              'pass.')
        return 2

    all_symbols = {s for _, _, _, s in citations}

    # A symbol's "reachability" signal is deliberately loose: count every
    # DISTINCT LINE across all of lib/ where the bare word `\bname\b`
    # appears at all — not just a `name(...)` call. This is wider than a
    # literal call-site check on purpose, because a huge fraction of real,
    # reachable Dart symbols are only ever referenced as a tear-off
    # (`onPressed: _pickFile`, no trailing paren), a getter access
    # (`.filteredEvents`), or a bare variable reference
    # (`noAnimationPageTransitionsTheme`) — none of which look like a call.
    # A symbol found on only ONE line in the entire tree (its own
    # declaration) has neither a call, a tear-off, nor a property read
    # anywhere else — the strongest signal this checker can produce without
    # a real Dart parser that it genuinely has no consumer.
    line_hits = {s: set() for s in all_symbols}
    for path in dart_sources():
        rel = os.path.relpath(path, ROOT)
        with open(path) as fh:
            for lineno, line_text in enumerate(fh, 1):
                for s in all_symbols:
                    if re.search(r'\b' + re.escape(s) + r'\b', line_text):
                        line_hits[s].add((rel, lineno))

    findings = []
    seen = set()
    for req_id, file_path, line, sym in citations:
        key = (req_id, file_path, line, sym)
        if key in seen:
            continue
        seen.add(key)
        hits = line_hits.get(sym, set())
        if len(hits) > 1:
            continue
        findings.append((req_id, file_path, line, sym, len(hits)))

    print(f'check_evidence_reachability: {len(citations)} evidence citations '
          f'with an extracted symbol, {len(all_symbols)} distinct symbols, '
          f'{len(findings)} with no apparent caller elsewhere in lib/.')

    unexplained = [f for f in findings if (f[0], f[3]) not in ALLOWED]
    stale_allows = sorted(k for k in ALLOWED if k not in {(f[0], f[3]) for f in findings})

    if stale_allows:
        print('\nAllowlist entries with NO finding any more (remove them):')
        for req_id, sym in stale_allows:
            print(f'  {req_id}: `{sym}`')

    unexplained.sort()
    shown = unexplained[:limit] if limit else unexplained
    if unexplained:
        print(f'\n{"showing all" if not limit else f"showing {len(shown)} of {len(unexplained)}"} '
              'leads (review, do not trust blindly):')
        for req_id, file_path, line, sym, hits in shown:
            print(f'  {req_id}: `{sym}` cited at {file_path}:{line} '
                  f'(found on {hits} line(s) total anywhere in lib/)')
        print('\nEach line above is a LEAD: this checker only knows a name '
              "and a citation, not whether that name really is the app's "
              'entry point for the requirement, or whether it is called via '
              'a tear-off/callback this regex cannot see. Hand-verify before '
              'treating it as a real gap — fix the evidence (or the code), '
              'or add it to ALLOWED with a reason.')

    if unexplained or stale_allows:
        return 1
    print('OK: no unresolved evidence-reachability leads.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
