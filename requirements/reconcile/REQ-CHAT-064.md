<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-064 — reconciliation

VERDICT IN AUDIT: missing
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Send three text messages while offline; confirm they render locally as unsent/pending, in order. | (new) | DEVICE-DONE | Live-verified 2026-08-27 against the mrgd project's real Synapse at http://127.0.0.1:8449 (data-loss/security audit, scenario D2, app network isolated via a killable local TCP proxy 127.0.0.1:8450 -> 127.0.0.1:8449 — neither the shared host firewall nor the server touched). Three messages sent while the proxy was down rendered as "Not sent" bubbles, in order, `3 msgs` in the room header. |
| C2 | Restore connectivity while the app keeps running; verify all three deliver, exactly once each. | (new) | DEVICE-DONE | Same session: restored the proxy, waited >60s (well past matrix-sdk's own retry/backoff window). `GET /_matrix/client/v3/rooms/{roomId}/messages` still returned an empty chunk — none delivered. This clause is DISPROVEN, not untested: the DEVICE-DONE status here means the scenario was actually run on a real device/server, not that it passed. |
| C3 | Kill and relaunch the app (network still down) before restoring connectivity; verify the three pending messages are still present locally after relaunch, and still deliver once connectivity returns. | (new) | DEVICE-DONE | Same session: reproduced twice — once via mere navigate-away/back within the same live process, once via a clean SIGTERM + relaunch. In both cases all three "Not sent" bubbles vanished entirely (room showed "0 msgs"/"No messages yet"); nothing to later deliver. Also disproven. |

## Test quality

| test | check | action |
|------|-------|--------|
| (none) | | this pass is verification-only; no automated regression test added |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| (none) | | | |

## ESCALATE

- Real, reproducible data-loss defect. See requirements/audit/chat_timeline.xml's
  `resend_queued_offline_messages_on_reconnect_req_audit` entry for the full evidence and a
  fix-shape hypothesis. Not fixed this pass (task was verification-only against a real,
  not-project-controlled homeserver).

## Notes

Split from REQ-CHAT-024 — see that ID's own reconciliation report and
requirements/map/chat_timeline.xml's inline comment for the split rationale. All three clauses
were exercised live against a real device/server (hence DEVICE-DONE, this project's convention
for "actually run on hardware/a real backend"), and all three failed — that is exactly why this
requirement's own VERDICT is `missing`, not `implemented`.

SUMMARY: REQ-CHAT-064 clauses=3 test=0 test-weak=0 e2e-tool=0 device-done=3 device-todo=0 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=1
