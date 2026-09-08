<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-053 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (no test exists)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Chat backup on a second account restores history | NONE | NONE | grep -rn "REQ-CHAT-053" test/ -> no hits; backup/restore requires real Matrix SSSS backend |
| C2 | Works with multiple accounts on one device | NONE | NONE | backup_page_test.dart tests widget rendering only, not actual backup/restore flow |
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
Chat backup/restore is a live/sync behaviour with no test. backup_page_test.dart (line 26-32) only verifies the page renders without crashing when the backend is unavailable — it does not exercise the actual backup enable/recovery key flow. Cross-account restore requires real encryption keys and a live Matrix session.

SUMMARY: REQ-CHAT-053 clauses=2 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=2 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
