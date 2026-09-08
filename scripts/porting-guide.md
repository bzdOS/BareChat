<!--
SPDX-FileCopyrightText: 2026-Present Contributors to BareChat

SPDX-License-Identifier: AGPL-3.0-or-later
-->

# Porting FluffyChat → BareChat: process & issue mapping

## Process
1. Before porting ANY feature → grep fluffychat GitHub issues for the feature name
2. Read closed issues — they contain bugfixes and edge cases
3. Implement in BareChat with those edge cases handled upfront
4. Mark the issue in the mapping below

## Feature ↔ Issue mapping

| Feature | FC Issues | BareChat status | Notes |
|---------|-----------|-----------------|-------|
| Login/register | — | ✅ | No OIDC (#3250) |
| Chat list | — | ✅ | |
| Chat view (messages) | — | ✅ | |
| Image sending | #3320, #3268 | ✅ | HEIC untested |
| Image preview | #3245 | ✅ | Hero broken |
| Reactions | #3314 | ✅ | No double-tap |
| Edit/Reply | #3275 | ✅ | |
| Room settings | — | ✅ | |
| Member list | — | ✅ | |
| User profile | #3298 | ✅ | |
| Slash commands | #3282 | ✅ | |
| Typing indicator | #3305 | ✅ | |
| Emoji picker | #3314, #3307 | ❌ | wait emoji_picker_flutter |
| Stickers | #3322 | ❌ | |
| Spaces | #3267 | ❌ | |
| Search | — | ❌ | |
| E2EE | #3290 | ❌ | needs vodozemac |
| Read markers | #3305 | ❌ | |
| Power levels | — | ❌ | |
| URL preview | — | ❌ | |
| VoIP/Calls | — | ❌ | |
| Push | #3308, #3297, #3241 | ❌ | only local notif |
| Voice messages | #3244, #3294 | ❌ | |
| Scheduled send | #3264 | ❌ | |
| Live location | #3279 | ❌ | |
| File sharing | #3323, #3331 | ❌ | only image |
| Dark theme | #3319 | ❌ | |
| Multi-account | #3277 | ❌ | |
| RTL | #3302, #3263 | ❌ | |
| HTML rendering | #3289 | ❌ | fragile stripHtml |
| Badges | #3296 | ❌ | |
| Share intent | #3324 | ❌ | Android only |

## Lessons learned (from FC bugs to avoid)
- #3312: 1min black screen on startup → show splash before sync
- #3298: avatar cache stale → invalidate on update
- #3275: edit gesture back keeps message → clear edit state properly
- #3267: spaces sidebar uncollapsible → if spaces not joined, hide sidebar
- #3245: ImageViewer shouldn't use root navigator
- #3224: "Show More" for long messages → don't truncate unconditionally
- #3319: dark theme button visibility → test on all platforms
