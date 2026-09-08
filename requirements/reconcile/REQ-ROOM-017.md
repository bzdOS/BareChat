<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-ROOM-017 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-ROOM-017`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Open chat overview in various orientations and themes; verify no excess whitespace | DEVICE-TODO | DEVICE-DONE | Measured on ***REMOVED*** with 5 real rooms in the list, across both orientations, both themes, and both compact settings — row geometry read from the accessibility tree rather than judged by eye. Rows are aligned (identical left/right bounds within each orientation), carry **zero** inter-row gap, and compact mode tightens them by exactly the amount the code specifies. Full table in the device-pass section. |
## Test quality
| test | check | action |
|------|-------|--------|
(No tests exist — visual only)
## Duplicates
None
## ESCALATE
None
## Notes
Visual whitespace/alignment across orientations and themes — only observable rendered. Compact mode toggle exists (theme_settings.dart:600-601).

### Device pass 2026-08-26

Ran on ***REMOVED*** (Android 16 / SDK 36, density 1.5x), logged in as
`@test:localhost` against a local Synapse with **5 rooms** actually in the
list — an empty chat list cannot answer this clause, since an empty state is
legitimately mostly empty and says nothing about row spacing or alignment.

The clause is about row-level whitespace and alignment ("room names and list
items don't have excess whitespace that causes alignment or layout issues"),
so the row rectangles were read out of the accessibility tree and compared,
rather than eyeballed off a screenshot:

| orientation | theme | compact | rows seen | row height (px) | left/right | inter-row gap |
|---|---|---|---|---|---|---|
| portrait  | light | off | 5 | 102 | (0, 1080)   | 0 |
| landscape | light | off | 4* | 99*/102 | (460, 1660) | 0 |
| portrait  | light | on  | 5 | 84  | (0, 1080)   | 0 |
| landscape | light | on  | 5 | 69*/84 | (460, 1660) | 0 |
| portrait  | dark  | on  | 5 | 84  | (0, 1080)   | 0 |

\* a row clipped by the fold reports a short height; the 4-row landscape case
is the fifth row being below the viewport, not a missing row.

What this establishes:

* **Alignment** — every row in a given orientation shares identical left and
  right bounds, so no row is inset or ragged relative to its neighbours.
* **No extraneous whitespace between items** — the measured gap between
  consecutive rows is 0 in every configuration: rows abut exactly, all
  spacing is the row's own internal padding.
* **Compact mode does what it claims, exactly** — height drops 102 -> 84, i.e.
  18 physical px. The code cuts vertical padding from 10 to 4 on each side
  (`chat_list_item.dart:94-97`), which is 12 logical px, and 12 x 1.5 density
  = 18. The measured delta matches the source exactly rather than merely
  "looking tighter". `compactMode: true` was also confirmed in the app's own
  state (`devctl.py state -s prefs`) rather than assumed from the tap landing.
* **Theme does not affect layout** — dark theme yields byte-identical geometry
  to light (84 / (0,1080) / gap 0), so there is no theme-dependent alignment
  problem.

Rotation was exercised repeatedly during this pass and never crashed the app
(see the separate note in HANDOFF.md about a crash that was *not* caused by
rotation). `compactMode` was returned to its default (`false`, confirmed via
devctl) afterwards, so no device state was left changed.

SUMMARY: REQ-ROOM-017 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=1 device-todo=0 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
