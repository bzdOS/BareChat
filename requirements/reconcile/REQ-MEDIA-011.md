<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-011 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 group (2 tests) now carries `covers: REQ-MEDIA-011 C1, C2`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Videos display at appropriate sizes | NONE | TEST | test/barechat/message_bubble_test.dart:1958 (added) — `expect(aspectRatio.aspectRatio, closeTo(640 / 480, 0.001))` for a 4:3 clip, distinguishing it from the 16:9 fallback |
| C2 | Theme integration without gaps | NONE | TEST | test/barechat/message_bubble_test.dart:1980 (added) — `expect(backgroundContainers.any((c) => c.color == theme.colorScheme.surfaceContainerHigh), isTrue)` |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | (none) | none pre-existing; new tests added below |

## Duplicates
None.

## ESCALATE
None.

## Notes
Second-look revisit: both clauses are cheaply testable — `_VideoContent`
(message_bubble.dart:7465) computes `ratio = widget.aspectRatio > 0 ?
widget.aspectRatio : 16/9` and feeds it straight into a real `AspectRatio`
widget, and paints a `Container(color: theme.colorScheme.surfaceContainerHigh)`
behind the poster frame — both are literal, deterministic widget-tree
properties, not something that needs real pixels.

New group `REQ-MEDIA-011: video sizing and theme integration`:
- C1 test pumps an `m.video` event with `info: {w: 640, h: 480}` (autoLoad
  true so the AspectRatio-bearing branch renders) and asserts the built
  `AspectRatio.aspectRatio` equals `640/480`, not the `16/9` fallback used
  when no dimensions are known — this catches a regression to a fixed/square
  video card.
- C2 test pumps a video with `info: {w: 1280, h: 720}` and asserts one of the
  `Container`s under the `AspectRatio` paints with
  `theme.colorScheme.surfaceContainerHigh`, not a hardcoded color.

Falsifiability verified for both: (1) temporarily hardcoded `ratio = 16/9`
(dropping the `widget.aspectRatio > 0 ? ... : ...` branch) — C1 test failed,
restored, passes again; (2) temporarily changed the background `Container`'s
color to `Colors.grey` — C2 test failed, restored, passes again.

SUMMARY: REQ-MEDIA-011 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=2 deleted=0 dupes=0 escalations=0
