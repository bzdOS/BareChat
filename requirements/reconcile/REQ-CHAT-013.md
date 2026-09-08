<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-013 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (already annotated by an earlier e2e pass; confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Long-press a message and tap "Message Info" or similar; verify timestamps are shown for sent, delivered, and read states. Verify the read timestamp updates if the recipient reads after you check. | E2E-TOOL | E2E-TOOL | tool/e2e_server_check.dart:3150 `covers: REQ-CHAT-013`, exercised by `check('chat-timeline: alice sees bob\', ...)` at tool/e2e_server_check.dart:3151 — a real backend/server check under `tool/e2e_*.dart`, not part of `flutter test` |

## Test quality

| test | check | action |
|------|-------|--------|
| (none) | | |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| (none) | | | |

## ESCALATE

- (none)

## Notes

This requirement was already exercised by an earlier device/e2e reconciliation pass
(see git log around "e2e:"/"device:" commits) via `tool/e2e_*.dart`, which runs against
a real backend/homeserver outside `flutter test`. Confirmed here: the `covers:` annotation
sits within 6 lines of an actual falsifiable `check(name, condition)` call (verified
programmatically across all annotations processed in this batch), not merely a comment.
Not re-verified by re-running the tool in this pass — that requires the live infrastructure
these tools target and is out of scope for a reconciliation report.

SUMMARY: REQ-CHAT-013 clauses=1 test=0 test-weak=0 e2e-tool=1 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
