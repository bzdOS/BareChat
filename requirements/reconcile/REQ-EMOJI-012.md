<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-EMOJI-012 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-EMOJI-012`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Send a sticker | DEVICE-TODO | DEVICE-TODO | Sticker send requires a live Matrix room; chat_view.dart:1820-1829 opens sticker picker as full-screen dialog. Attempted live this pass on this host's own Linux desktop build, logged in as `test` against the local Synapse with a real room open: reached the Stickers picker (it correctly shows "No sticker packs yet") and tried importing a real test sticker via "Import from zip", but the native GTK file-chooser it opens produced no window this session's `xdotool`/D-Bus tooling could find or drive (headless Xvfb+fluxbox has no `org.freedesktop.impl.portal.FileChooser` and no window manager decoration to search for), so the import — and therefore the actual send — could not be completed. Same blocker recorded in REQ-EMOJI-020 C2. Stays DEVICE-TODO. |
| C2 | Tap sticker to expand; full sticker image appears without corruption | DEVICE-TODO | DEVICE-TODO | chat_view.dart:3828 sticker events take the image path; message_bubble.dart:135-156 builds `_ImageContent` with `onFullscreen`; image_preview.dart:35-52 renders `Image.network` with loading/error states |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | — | Sticker expand is a network-dependent UI flow requiring a live MXC URL. Cannot be tested in a widget test sandbox. |

## Duplicates
| a | b | identical in | action |
|---|---|-------------|--------|
| (none) | | | |

## ESCALATE
- (none)

## Notes
SUMMARY: REQ-EMOJI-012 clauses=2 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=2 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
