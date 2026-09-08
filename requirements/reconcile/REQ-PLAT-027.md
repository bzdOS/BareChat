<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
# REQ-PLAT-027 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-PLAT-027`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Open TestFlight on iOS; verify latest FluffyChat beta build is listed and installs | DEVICE-TODO | DEVICE-TODO | Requires real TestFlight access and iOS device. Audit evidence shows `scripts/release-ios-testflight.sh` for build/upload. |
| C2 | Install subsequent beta build; verify About/Settings shows new build version matching TestFlight listing | DEVICE-TODO | DEVICE-TODO | Requires real TestFlight install and version comparison. |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | — | Both clauses require real TestFlight distribution |

## Duplicates
None.

## ESCALATE
None.

## Notes
TestFlight verification is inherently a release/distribution concern, not a widget-test concern.

SUMMARY: REQ-PLAT-027 clauses=2 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=2 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
