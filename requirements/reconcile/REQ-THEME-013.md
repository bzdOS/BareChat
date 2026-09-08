<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-013 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-THEME-013`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Navigate to channel with transparent avatar; confirm transparent parts show page background | DEVICE-TODO | TEST | test/barechat/bc_avatar_test.dart (new group) `an avatar with a real image forces backgroundColor transparent...` — `expect(circleAvatar.backgroundColor, Colors.transparent, ...)`; paired with `the letter-fallback avatar (no image) keeps CircleAvatar's normal themed fill instead` — `expect(circleAvatar.backgroundColor, isNull)` |
## Test quality
| test | check | action |
|------|-------|--------|
| bc_avatar_test.dart (existing) | Tests avatar rendering and fallback, not transparency | unchanged |
| bc_avatar_test.dart (new group) | asserts `CircleAvatar.backgroundColor` | added; falsifiability checked |
## Duplicates
None
## ESCALATE
None
## Notes
Re-grepped: `grep -n "transparent\|backgroundColor" test/barechat/bc_avatar_test.dart` -> no hits before this pass, confirming the prior NONE-equivalent (recorded as DEVICE-TODO) was still accurate.

On reflection this clause is not actually device-only the way a real OS nav-bar/status-bar color is (REQ-THEME-004/012, left untouched below): `bc_avatar.dart:68-83` sets `CircleAvatar(backgroundColor: Colors.transparent, backgroundImage: ...)` — Flutter's compositor guarantees a widget with `backgroundColor: Colors.transparent` shows whatever is painted behind it; that is not a platform-dependent rendering nuance, it is `flutter_test`-testable framework behavior. The new test asserts the actual property CircleAvatar receives, in both the "has an image" case (must be transparent) and the letter-fallback case (must keep the normal themed fill, since there's no image to peek through) — a real regression in `bc_avatar.dart:77`'s conditional would be caught immediately.

Falsifiability: temporarily changed `bc_avatar.dart:77` from
`backgroundColor: resolved != null ? Colors.transparent : null` to
`backgroundColor: null` — the new "real image" test failed
(`Expected: Instance of 'MaterialColor' ... Actual: <null>` — style, not
transparent). Reverted (confirmed via `git diff --stat` showing no diff) and
reran the file to confirm both tests, and the rest of the file, pass.

SUMMARY: REQ-THEME-013 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=1 deleted=0 dupes=0 escalations=0
