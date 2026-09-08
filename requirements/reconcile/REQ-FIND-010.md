<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-FIND-010 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-FIND-010`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Open "Send image" file picker; verify all available formats shown | DEVICE-TODO | DEVICE-TODO | chat_view.dart:280,289-294 uses `ImagePicker().pickImage(source: ImageSource.gallery)` with no file-type restriction — platform native picker shows all formats |
| C2 | Can filter or see multiple formats like PNG, GIF, WebP | DEVICE-TODO | DEVICE-TODO | Native platform picker handles format filtering; the app no longer restricts to JPG |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | — | File picker format list is determined by the platform's native picker, not app code. Cannot be tested in a widget test sandbox. |

## Duplicates
| a | b | identical in | action |
|---|---|-------------|--------|
| (none) | | | |

## ESCALATE
- (none)

## Notes
SUMMARY: REQ-FIND-010 clauses=2 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=2 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
