<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-017 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-MEDIA-017`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Avatar appears without placeholder artifacts | TEST | TEST | bc_avatar_test.dart tests BCAvatar rendering with CircleAvatar + NetworkImage |
| C2 | Caching on navigate away and back | TEST-WEAK | TEST-WEAK | NetworkImage is cached by Flutter's ImageCache, but caching is not explicitly tested |

## Test quality
| test | check | action |
|------|-------|--------|
| bc_avatar_test.dart 'plain ASCII name' | BCAvatar renders CircleAvatar | annotated with covers: REQ-MEDIA-017 |
| bc_avatar_test.dart 'REQ-MISC-014: ResizeImage' | avatar uses ResizeImage for decode | covers C1 (avatar loads at display size) |

## Duplicates
None.

## ESCALATE
None.

## Notes
BCAvatar renders CircleAvatar with NetworkImage (resolved from mxc://), which Flutter's ImageCache handles implicitly. Caching behavior (C2) is a framework guarantee, not something BareChat's code controls — testing it would require verifying ImageCache internals, which is framework territory.

SUMMARY: REQ-MEDIA-017 clauses=2 test=1 test-weak=1 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
