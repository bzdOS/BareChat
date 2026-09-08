<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-023 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-PLAT-023`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Open chat with .jpg/.png images including malformed image — each displays without blank screen | TEST-WEAK | TEST | `message_bubble_test.dart:2318-2334` — test `'a JPEG that fails to load keeps the original generic retry message'` pumps a `.jpg` bubble whose `imageUrl` is `https://example.invalid/photo.jpg` (RFC 2606 reserved-invalid TLD, so `Image.network` reliably fails and drives `errorBuilder` without flakiness — see the comment at :2288), then asserts `expect(find.text('Image failed to load'), findsOneWidget)` and `expect(find.text('Tap to retry'), findsOneWidget)`. This is a real, named assertion that a failed/malformed .jpg shows a specific retry affordance rather than a blank screen — the exact thing C1 promises. Second-look re-grep: `grep -n "REQ-PLAT-023" test/` previously found nothing; the test existed under the REQ-CHAT-040 group but had never been annotated for this requirement, so the graph could not see it. Annotated `// covers: REQ-PLAT-023 C1` above the test. |
| C2 | Play a video attachment — plays to completion without crash | DEVICE-TODO | DEVICE-TODO | Video playback is delegated to `launchUrl` (OS player), not in-app decode — structurally cannot crash in-app. |
| C3 | Repeat on iPhone XR — same result on lower-memory hardware | DEVICE-TODO | DEVICE-TODO | Requires real iPhone XR hardware. |

## Test quality
| test | check | action |
|------|-------|--------|
| `message_bubble_test.dart:2318` JPEG-fails-to-load test | `find.text('Image failed to load')` / `find.text('Tap to retry')` findsOneWidget | annotated `covers: REQ-PLAT-023 C1`; this is the real, falsifiable evidence for C1, not the errorBuilder guard alone |
| `image_preview_test.dart` REQ-MEDIA-004/REQ-PLAT-033 groups | BCImagePreview renders at multiple sizes without overflow/exception | still only implicit (never feeds a failing URL); superseded as C1's primary evidence by the message_bubble_test.dart test above |

## Duplicates
None.

## ESCALATE
None.

## Notes
No new test written. On this second look, `message_bubble_test.dart:2288-2334` (the `REQ-CHAT-040` group) turned out to already contain a second test — `'a JPEG that fails to load keeps the original generic retry message'` — that does exactly what C1 asks: feeds a `.jpg` whose network load fails (via the reserved-invalid `example.invalid` TLD, chosen specifically to avoid flakiness) and asserts the specific non-blank retry UI that appears instead. It had never been annotated for REQ-PLAT-023, so `req_coverage.py` and the previous pass both missed it. Added the annotation; no code or test body changed. C2/C3 remain `DEVICE-TODO` as before — re-confirmed unchanged (video playback is delegated to the OS player; iPhone XR needs real hardware).

SUMMARY: REQ-PLAT-023 clauses=3 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=2 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
