<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MISC-024 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing test/barechat/sync_usecase_test.dart coverage confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Fully kill the app process and relaunch it; verify the room is present in the chat list immediately, before any new sync completes. | TEST | DEVICE-DONE | Re-verified live 2026-08-27 against the mrgd project's real Synapse at http://127.0.0.1:8449 (data-loss/security audit, scenario D5), on top of the pre-existing test/barechat/sync_usecase_test.dart coverage. SIGKILLed the app and relaunched it fully offline (`unshare --net`, confirmed via rust-sdk's own `NetworkUnreachable` errors in the log). The chat list, including the real last-message preview text for a genuinely-delivered message, appeared immediately. |

## Test quality

| test | check | action |
|------|-------|--------|
| test/barechat/sync_usecase_test.dart | seed-from-empty-poll-queue + declines-to-overwrite-fresher-sync cases | pre-existing, confirmed still present; not modified this pass |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| (none) | | | |

## ESCALATE

- (none) — this requirement's own fix holds against a real server.

## Notes

This requirement was previously verified only via `flutter test` (hermetic) and an earlier
live pass on `***REMOVED***` (see requirements/audit/other.xml's own evidence). This
reconciliation adds a second, independent live confirmation against a DIFFERENT real
homeserver this project does not control, specifically targeting the "no waiting for a fresh
sync" and "network genuinely absent" parts of the verify text (the earlier device pass killed
the process but did not also remove network).

A distinct gap was found in the SAME live session: opening the room itself (not just the chat
list) fails to show that same cached message while offline. This does not belong to this
requirement, which is specifically about the chat LIST restoring from the local store — split
out to REQ-MISC-026 (new, VERDICT=missing) rather than downgrading this ID's verdict, per this
project's "no partial as resting state" rule.

SUMMARY: REQ-MISC-024 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=1 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
