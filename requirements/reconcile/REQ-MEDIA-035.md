<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-035 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-MEDIA-035 C1`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | PDF opens in document viewer | NONE | TEST | test/barechat/message_bubble_test.dart:2159 (added) — same test as REQ-MEDIA-024, using a `.pdf` filename; `expect(fakeLauncher.launchCalls, ['https://example.invalid/report.pdf'])` and `expect(find.byType(AlertDialog), findsNothing)` |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | (none) | none pre-existing; new test added below |

## Duplicates
Overlaps with REQ-MEDIA-024 by design — the m.file tap handler is one shared
code path (message_bubble.dart:818-837) for all file types including PDFs,
so one new test legitimately covers both requirements' C1 with two separate
`covers:` annotations, same as the original report already noted this
overlap.

## ESCALATE
None.

## Notes
Second-look revisit, same reasoning as REQ-MEDIA-024: real PDF-reader
resolution is an OS concern outside `flutter test`, but "the code calls
launchUrl on the resolved URL, no save-prompt dialog in between" is
verifiable via the existing `_FakeUrlLauncher` mock in this test file, and
that IS what the requirement's clause is actually asking to observe from
inside BareChat. See REQ-MEDIA-024.md for the full evidence and the
falsifiability check (same test, same break/restore cycle).

SUMMARY: REQ-MEDIA-035 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
