<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PUSH-018

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Badge count matches unread rooms; mark-read -> badge zero | NONE | NONE | grep -rn "REQ-PUSH-018" test/ tool/ -> no hits |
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
Badge count has no test. A unit test could assert the badge reflects unread count.

SUMMARY: REQ-PUSH-018 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=1 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
