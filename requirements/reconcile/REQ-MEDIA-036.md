<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-036 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Back gesture closes fullscreen, returns to chat | DEVICE-TODO | DEVICE-TODO | Android back gesture only observable on real Android hardware |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | (none) | Android back-gesture navigation is DEVICE-TODO |

## Duplicates
None.

## ESCALATE
None.

## Notes
BCImagePreview has no PopScope override, so Android's back gesture (mapped to Navigator.pop by Flutter) closes the viewer. This is only testable on real Android hardware.

SUMMARY: REQ-MEDIA-036 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=1 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
