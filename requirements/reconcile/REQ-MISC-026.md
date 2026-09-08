<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MISC-026 — reconciliation

VERDICT IN AUDIT: missing
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Kill the app, remove network connectivity, relaunch, open a room with previously-cached messages; verify the message is shown in the timeline, not just the chat list's preview text. | (new) | DEVICE-DONE | Live-verified 2026-08-27 against the mrgd project's real Synapse at http://127.0.0.1:8449 (data-loss/security audit, scenario D5). Sent a real message, confirmed delivered server-side, SIGKILLed the app and relaunched fully offline (`unshare --net`). Chat list's last-message preview correctly showed the cached text (proving REQ-MISC-024's fix genuinely populated the local store). Opening the room itself immediately showed "Couldn't load messages: ... GetMessages failed: error sending request" with no fallback to cached content — reproduced twice, including after tapping "Retry". This clause is DISPROVEN, not untested. |

## Test quality

| test | check | action |
|------|-------|--------|
| (none) | | this pass is verification-only; no automated regression test added |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| (none) | | | |

## ESCALATE

- Real, reproducible defect: `barechat_get_messages` (native/barechat_core/src/lib.rs:3073)
  routes exclusively through matrix-sdk's `Room::messages()`, a live pagination call with no
  cache-fallback when the network call itself fails — see requirements/audit/other.xml's
  `read_cached_room_history_offline_req_audit` entry. Not fixed this pass (task was
  verification-only against a real, not-project-controlled homeserver).

## Notes

Split from REQ-MISC-024 — see that ID's own reconciliation report and
requirements/map/other.xml's inline comment for the split rationale.

SUMMARY: REQ-MISC-026 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=1 device-todo=0 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=1
