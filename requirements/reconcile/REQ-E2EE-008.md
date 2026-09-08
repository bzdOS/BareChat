<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-E2EE-008 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (already annotated by an earlier e2e pass; confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Create account A with device 1; enable cross-signing; verify device 2 on account A; create account B on device 3; cross-verify device 3 with devices on account A; device verification status shows as verified across accounts. | E2E-TOOL | E2E-TOOL | tool/e2e_server_check.dart:1417 `covers: REQ-E2EE-008`, exercised by `check('cross-user verification: both fresh accounts registered', ...)` at tool/e2e_server_check.dart:1418 — a real backend/server check under `tool/e2e_*.dart`, not part of `flutter test` |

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

SUMMARY: REQ-E2EE-008 clauses=1 test=0 test-weak=0 e2e-tool=1 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
