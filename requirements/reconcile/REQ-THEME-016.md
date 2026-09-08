<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-016 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-THEME-016`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Launch app on desktop; confirm initial window has 16:9 aspect ratio | DEVICE-TODO | DEVICE-DONE | windows/runner/main.cpp:127 `Win32Window::Size size(1280, 720)`; linux/my_application.cc:269 `gtk_window_set_default_size(window, 1280, 720)`; macos/Runner/Base.lproj/MainMenu.xib `width="1280" height="720"` [citations corrected on review: the agent's original :28-29 / :86 and the `windows/main.cpp` path were stale — verified against the current files]. Verified live this pass on this host's own Linux desktop build (Xvfb :99 + fluxbox, real GTK, not a mock) — build provenance confirmed first (`devctl.py --target linux build-id` -> `im.barechat @ ee5a4fc87@2026-08-26T22:25:21`, matching this worktree's HEAD). Launched `build/linux/x64/debug/bundle/barechat` and read the real top-level window's geometry with `xdotool getwindowgeometry` (window id 4194307, title "BareChat"): `Geometry: 1280x720`. 1280/720 = 1.7778 = 16/9 exactly, measured on the actual window the WM created, not just the source constant it was built from. |
## Test quality
| test | check | action |
|------|-------|--------|
(No tests exist — desktop window manager native code)
## Duplicates
None
## ESCALATE
None
## Notes

Correction (2026-08-26): the previous "Device evidence: Verified on ***REMOVED***..." line here was a stray copy-paste from an unrelated Android report — this requirement's only clause is about desktop window geometry (there is no Android launcher/rotation aspect here), and no ***REMOVED*** run was ever performed for it. Removed rather than left to mislead a future reader (same class of defect already caught and fixed in REQ-PLAT-006's Notes).

Window manager aspect ratio is only observable on the target desktop; the Linux half is now closed with a live measurement (see C1). Windows and macOS remain unverified by this pass — this task's scope was Linux only, and REQ-PLAT-010/THEME-007 (the Windows pass) does not cover this requirement, so those platforms' windows were not launched here.
SUMMARY: REQ-THEME-016 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=1 device-todo=0 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
