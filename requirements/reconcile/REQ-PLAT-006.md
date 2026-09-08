<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-006 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-PLAT-006`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | With the app already running, launch again via icon or deep link — no second window opens | DEVICE-TODO | DEVICE-DONE | Verified live this pass on this host's own Linux desktop target (Xvfb :99 + fluxbox, `flutter build linux --release`, real GTK/D-Bus, not a mock). Launched `build/linux/x64/release/bundle/barechat`, confirmed one window via `xdotool search --name BareChat` (window IDs 4194305/4194342/4194307), launched a second `barechat` process pointed at the same display: it exited 0 with an empty log (D-Bus single-instance activation, no new GtkWindow created), and the window ID set was unchanged afterward. |
| C2 | The deep link reaches the running instance | DEVICE-TODO | DEVICE-DONE | Verified live this pass, same session as C1: with the primary instance launched under `BARECHAT_DEBUG_OPEN=1`, ran `barechat "im.barechat://open?room=%21testroom:example.org"` as a second process (exit 0, empty own log — pure forwarder, no window). The PRIMARY instance's log received it end to end: `BARECHAT_DEBUG_OPEN: received im.barechat://open/?room=...` (native, my_application.cc) followed by `BARECHAT_DEBUG_OPEN_DART: gtk open listener received ...` (Dart side) — confirming the URI crosses the whole native→Dart forwarding path, not just the D-Bus hop. Primary process (same pid) stayed alive throughout, no crash.
| C3 | Launch under GNOME, switch DE, return — app still logged in, no re-auth | DEVICE-TODO | DEVICE-TODO | Requires real GNOME/KDE session switch. Audit evidence shows session persistence is file-based (no D-Bus/keyring dependency). |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | — | All clauses require real desktop runtime |

## Duplicates
None.

## ESCALATE
None.

## Notes

Correction (2026-08-25): the previous "Device evidence: Verified on ***REMOVED***..." line here was a stray copy-paste from an unrelated Android report — this requirement has no Android clause, and no ***REMOVED*** run was ever performed for it. Removed rather than left to mislead a future reader.

All three clauses are platform-level behaviors (D-Bus single-instance/open forwarding, named mutex on Windows, DE switching) that cannot be exercised in `flutter test`. C1/C2 were closed this pass with a real live run on this host's own Linux desktop build (see the evidence cells above). C3 (surviving a GNOME→KDE desktop-environment switch) stays DEVICE-TODO — that genuinely needs two real DE sessions, not reproducible under a headless Xvfb+fluxbox setup.

SUMMARY: REQ-PLAT-006 clauses=3 test=0 test-weak=0 e2e-tool=0 device-done=2 device-todo=1 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
