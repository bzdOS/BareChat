<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-006 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-MEDIA-006 C1`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Images appear without flashing/flickering | NONE | TEST | test/barechat/message_bubble_test.dart:2645 (added) — calls the real `loadingBuilder` closure directly with `progress: null` and asserts `identical(result, child)` is true, and with a non-null progress asserts it is false |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | (none) | none pre-existing; new test added below |

## Duplicates
None.

## ESCALATE
None.

## Notes
Second-look revisit. The full user-observable claim ("scroll through messages;
images appear without flashing or flickering") genuinely stays outside
`flutter test`'s reach — that needs real network image decode timing and real
scroll physics. But the *specific mechanism* the original evidence names —
`loadingBuilder` (message_bubble.dart:7405) returning the already-built
`child` unchanged once `progress == null`, instead of swapping in a fresh
placeholder — is a plain closure with two branches, and BCMediaImage exposes
it as a public field (`loadingBuilder`), so it's callable directly without
faking a real network fetch.

New test `'once decoded, the image loadingBuilder keeps the same child
instead of swapping in a placeholder'`: pumps an image bubble, grabs the
`BCMediaImage` instance's `loadingBuilder`, calls it once with
`progress: null` and once with a real `ImageChunkEvent`, and asserts the
first call returns the identical `child` reference while the second does
not. If this branch regressed to always rebuilding a placeholder, every
already-decoded image would flash back to a blank box on every rebuild
(e.g. every scroll-triggered relayout) — exactly the flicker this
requirement is about.

Falsifiability verified: temporarily removed the `if (progress == null)
return child;` guard so the builder always rebuilt the placeholder — test
failed as expected, then restored the original code — passes again.

SUMMARY: REQ-MEDIA-006 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=1 deleted=0 dupes=0 escalations=0
