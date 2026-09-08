<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-032 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now explicitly carries `covers: REQ-MEDIA-032 C1` (was cited as tangential evidence but not annotated)

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | GIF plays as animation, not static frame | TEST-WEAK | TEST-WEAK | test/barechat/gif_frame_timing_test.dart:41-90 — proves `dart:ui.instantiateImageCodec` preserves per-frame delay timing for a real 3-frame GIF; does not itself pump a `BCMessageBubble`/GIF message |

## Test quality
| test | check | action |
|------|-------|--------|
| gif_frame_timing_test.dart:41 | TEST-WEAK, tangential | annotated (`covers: REQ-MEDIA-032 C1`) so the graph reflects the real, honest strength; left as TEST-WEAK, not strengthened |

## Duplicates
None.

## ESCALATE
None.

## Notes
Second-look revisit, genuinely investigated a strengthen and decided against
it. `message_bubble.dart` renders GIF content with a plain
`Image.network(widget.imageUrl, ...)` (via `BCMediaImage`, confirmed no
`.gif`-specific rendering branch exists — `grep -n "\.gif\|isGif" lib/barechat/
ui/widgets/message_bubble.dart` -> only one hit, an icon-color lookup at
line ~3236, unrelated to rendering). The only way to close this clause for
real (not just closer to real) is to pump a `BCMessageBubble` with a genuine
multi-frame animated GIF served through a mocked `Image.network` and observe
actual frame-cycling over time — that needs a full `HttpOverrides`/network
mock feeding real GIF bytes plus `tester.runAsync` around the decode (per
this repo's own documented `ui.instantiateImageCodec`-under-fake-async
quirk), and even then would mostly be re-testing Flutter's own `Image`
widget's built-in animation controller, not BareChat code. Given the
underlying codec mechanism is already proven at the `dart:ui` layer by the
existing test, and BareChat's own code path adds zero GIF-specific logic to
verify, building that harness would cost real engineering effort for a test
that ultimately still wouldn't prove more than "Flutter's Image widget
animates GIFs" — which isn't in question. Leaving TEST-WEAK, now explicitly
annotated instead of silently cited as evidence, is the honest answer.

`grep -rn "REQ-MEDIA-032" test/` before this pass: no hits (the evidence was
never turned into an annotation) — confirmed the graph gap the earlier
report's own SUMMARY line (test-weak=1) implied but didn't make visible.

SUMMARY: REQ-MEDIA-032 clauses=1 test=0 test-weak=1 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
