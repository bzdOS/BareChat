<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-008 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-MEDIA-008`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Image expands to full chat width on desktop | NONE | TEST | test/barechat/message_bubble_test.dart:2606 (added) — asserts `mediaImage.width == double.infinity` and `expect(wide.width, greaterThan(narrow.width))` for the same bubble at two different `setSurfaceSize` widths |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | (none) | none pre-existing; new test added below |

## Duplicates
None.

## ESCALATE
None.

## Notes
Second-look revisit: on re-investigation this clause is cheaply and honestly
testable, contrary to the earlier "visual, low value" call. The mechanism the
requirement is really about — `BCMediaImage(width: double.infinity)` in
`message_bubble.dart` (still at line 7348, near a comment explicitly citing
REQ-MEDIA-008) filling whatever width the outer `0.75 * screen width`
container gives it, instead of a fixed thumbnail size — is a deterministic
layout property, not something that needs real pixels or a real network
image. New test:
`'desktop width: a loaded image expands to fill the bubble width, not a fixed
thumbnail size'` pumps the same image bubble at two `tester.binding.setSurfaceSize`
widths (500 and 1400) and checks two things: (1) `BCMediaImage.width` is
literally `double.infinity`, and (2) the rendered box (`tester.getSize`) at
the wide surface is strictly larger than at the narrow one — proving the
image actually grows with available width rather than being pinned to a
fixed size. Falsifiability verified: changed `width: double.infinity` to
`width: 240` in `message_bubble.dart`, reran, watched it fail (assertion on
`mediaImage.width`), then restored the original code and reran — passes.

SUMMARY: REQ-MEDIA-008 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=1 deleted=0 dupes=0 escalations=0
