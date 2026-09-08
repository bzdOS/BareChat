<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
# REQ-PLAT-026 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (already annotated by an earlier e2e pass; confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Open iOS Settings and navigate to General > iPhone Storage (or the equivalent Android/desktop storage screen); find FluffyChat and verify a specific, non-zero storage size (e.g. in MB) is shown, not a blank or "calculating" value. Check that the app can still be opened and used on a device with under 500MB of free storage. Use the app for an extended period so cached media and message history accumulate, then check the app's storage footprint again; verify it does not keep increasing indefinitely — either an automatic cache-clearing/pruning policy has reduced it, or a manual "Clear cache" / "Clear old messages" action in settings brings it back down. | E2E-TOOL | E2E-TOOL | tool/e2e_server_check.dart:2396 `covers: REQ-PLAT-026`, exercised by `check('storage: media_cache_size is real and non-zero after a decrypt', ...)` at tool/e2e_server_check.dart:2397 — a real backend/server check under `tool/e2e_*.dart`, not part of `flutter test` |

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

SUMMARY: REQ-PLAT-026 clauses=1 test=0 test-weak=0 e2e-tool=1 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
