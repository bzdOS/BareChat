<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-EMOJI-020 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-EMOJI-020`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | On iOS, send emoji; display fully without cropping | DEVICE-TODO | DEVICE-TODO | No platform-specific code paths (grepped `Platform.isIOS`/`Platform.isLinux` — no hits); rendering uses `BoxFit.contain` uniformly |
| C2 | On Linux, send stickers; display without distortion | DEVICE-TODO | DEVICE-TODO | sticker_manager.dart:285,365,467 use `BoxFit.contain`; no platform gating. Attempted live this pass on this host's own Linux desktop build (provenance confirmed via `devctl.py build-id`; logged in as `test` against the local Synapse) — opened the Stickers picker (see C3), which correctly reports "No sticker packs yet" and offers "Import from zip". Prepared a real test sticker (a non-square 200x100 PNG in a zip, deliberately non-square so any aspect-ratio distortion would be visible) and drove the picker's "Import from zip" button, but the native GTK file-chooser it opens could not be completed under this headless Xvfb+fluxbox setup: no new top-level window appeared for `xdotool search` to find or drive (checked immediately after the click), and there is no `org.freedesktop.impl.portal.FileChooser` service on this session's D-Bus for `flutter_local_notifications`/`file_picker` to fall back to. Could not get past this to an actual sticker send, so the display-fidelity half of the clause is still unproven live; stays DEVICE-TODO. The source-level guarantee (`BoxFit.contain`, no platform gating) is unchanged from the prior audit. |
| C3 | Sticker selection window large enough to display thumbnails clearly | DEVICE-TODO | DEVICE-DONE | chat_view.dart:1820-1829 `Dialog.fullscreen`; sticker_manager.dart:268,447 4-column `GridView`. Measured live this pass: with the Stickers picker open (same session as C2), the dialog's white content area was located in a full-window screenshot by pixel-color scan (PIL, matching the dialog's `(249,249,249)` fill against the `(114,114,114)` scrim behind it) rather than eyeballed — `x: 319..958` (width 639px), `y: 203..742` (height 539px, clipped by the 720px-tall window) within the measured 1280x720 window from THEME-016 C1. That is roughly half the window's width and three-quarters of its height. A 4-column `GridView` in a 639px-wide content area gives each thumbnail cell on the order of ~150px square before padding — comfortably large enough for a clear thumbnail, not a cramped strip. (No sticker packs were successfully imported this pass — see C2 — so this measures the picker chrome's size, not actual rendered thumbnail pixels.) |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | — | Render fidelity (no crop/distortion) is only observable on real hardware. Sticker grid layout could be widget-tested but the requirement explicitly focuses on visual fidelity across platforms. |

## Duplicates
| a | b | identical in | action |
|---|---|-------------|--------|
| (none) | | | |

## ESCALATE
- (none)

## Notes
C1 (iOS emoji cropping) is out of scope for this pass (no iOS device available) and unchanged.
SUMMARY: REQ-EMOJI-020 clauses=3 test=0 test-weak=0 e2e-tool=0 device-done=1 device-todo=2 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
