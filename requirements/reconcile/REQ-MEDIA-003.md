<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-003 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Select 4K/slo-mo video from camera roll | DEVICE-TODO | DEVICE-TODO | iOS camera-roll selection only observable on real iOS hardware |
| C2 | Uploads successfully | DEVICE-TODO | DEVICE-TODO | Upload via barechat_upload_media() requires real network |
| C3 | Recipients can view it | DEVICE-TODO | DEVICE-TODO | External viewer launch requires real device |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | (none) | All clauses are DEVICE-TODO — no widget test possible |

## Duplicates
None.

## ESCALATE
None.

## Notes
ImagePicker + upload + external viewer is entirely device-dependent. No widget tests are possible.

SUMMARY: REQ-MEDIA-003 clauses=3 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=3 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
