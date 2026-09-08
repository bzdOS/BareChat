<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
# REQ-MISC-011

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | User-Agent / custom header includes FluffyChat version | NONE | NONE | grep -rn "REQ-MISC-011" test/ tool/ -> no hits |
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
User-Agent version has no test. A unit test could assert the header string contains the version number.

SUMMARY: REQ-MISC-011 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=1 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
