<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-024 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-MEDIA-024 C1`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | File opens directly in default viewer | NONE | TEST | test/barechat/message_bubble_test.dart:2158 (added) — `expect(fakeLauncher.launchCalls, ['https://example.invalid/report.pdf'])` and `expect(find.byType(AlertDialog), findsNothing)` |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | (none) | none pre-existing; new test added below |

## Duplicates
None (see REQ-MEDIA-035 below — same code path, same new test covers both by design, not accidental duplication: they are two separate requirements for the same mechanism).

## ESCALATE
None.

## Notes
Second-look revisit. What actually happens on real OS-level file-open routing
does stay untestable (that part of the earlier report's reasoning is right),
but the clause this repo can actually verify — "the code launches the
resolved URL directly, with nothing shown in between that asks to save
first" — was left NONE only because nobody wired up the platform mock this
file already has for exactly this purpose:
`test/barechat/message_bubble_test.dart`'s `_FakeUrlLauncher` (used
elsewhere for REQ-CHAT-037's mailto:/geo: link tests) intercepts
`UrlLauncherPlatform.instance` so `launchUrl` calls are observable without a
real platform channel.

New group `REQ-MEDIA-024/REQ-MEDIA-035: tapping a file/PDF attachment opens
it directly, no save prompt` pumps an `m.file` bubble, taps the "Open file"
`InkWell` (message_bubble.dart:821, the FC #2009 handler), and asserts (1)
`fakeLauncher.launchCalls` records exactly the resolved URL, and (2) no
`AlertDialog` or "Save..." text appears anywhere in the tree — directly
verifying "opens directly ... instead of prompting to save".

Falsifiability verified: temporarily replaced the `if (await canLaunchUrl(...))
await launchUrl(...)` body with a no-op — test failed (empty launchCalls),
then restored the original code — passes again.

SUMMARY: REQ-MEDIA-024 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=1 deleted=0 dupes=0 escalations=0
