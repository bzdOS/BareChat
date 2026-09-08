<!--
SPDX-FileCopyrightText: 2026-Present Contributors to BareChat

SPDX-License-Identifier: AGPL-3.0-or-later
-->

# FluffyChat Issues by Feature Group

Total: 1000 items (388 issues, 612 PRs)
Issue range: #2316 — #3334
Date range: 2025-11-06 — 2026-07-29

_Note: older issues (pre-#2308) not accessible via page-based API — needs cursor pagination_

## Summary

| # | Group | Issues | Open | Closed | % of issues |
|---|---|---|---|---|---|
|  1 | auth_login                |  22 |  11 |  11 | 6% |
|  2 | build_ci                  |   2 |   0 |   2 | 1% |
|  3 | calls_voip                |   2 |   2 |   0 | 1% |
|  4 | chat_timeline             |  83 |  46 |  37 | 21% |
|  5 | e2ee_crypto               |  90 |  55 |  35 | 23% |
|  6 | emoji_stickers            |  22 |  20 |   2 | 6% |
|  7 | localization              |   1 |   1 |   0 | 0% |
|  8 | media_files               |  32 |  16 |  16 | 8% |
|  9 | other                     |  34 |   5 |  29 | 9% |
| 10 | platform                  |  15 |   3 |  12 | 4% |
| 11 | push_notifications        |  41 |  20 |  21 | 11% |
| 12 | search_filter             |  13 |  12 |   1 | 3% |
| 13 | spaces_rooms              |  21 |  18 |   3 | 5% |
| 14 | ui_theme                  |  10 |   8 |   2 | 3% |

---
## All Issues by Group

## auth_login
_22 issues — 11 open, 11 closed_

- #2327 🔴 2025-11-08 [bug] Unnecessary join events shown
- #2339 ✅ 2025-11-12 [bug] Authentification login isn't sent to Fediverse
- #2402 ✅ 2025-12-04 [bug] Cannot connect to homeserver
- #2413 ✅ 2025-12-10 [bug] FluffyChat should recognize the homeserver and allow login, as it works in ElementX.
- #2467 ✅ 2026-01-03 [bug] This app is DELETING my chat history! Easy to test for krille-chan
- #2542 🔴 2026-02-09 [enhancement] Send custom state events
- #2724 ✅ 2026-03-17 [bug] Can’t send photos from the default camera app
- #2798 ✅ 2026-03-30 [bug] Unable to create an account on a new homeserver
- #2815 🔴 2026-04-03 [bug] Account management link uses issuer URL instead of account_management_uri from auth metadata (MSC2965)
- #2824 ✅ 2026-04-05 [] Fluffy chat account
- #2836 ✅ 2026-04-09 [bug] "Write a message" box does not allow pasting images (iOS)
- #2845 🔴 2026-04-10 [bug] Homeserver URL changes aren't followed
- #2868 🔴 2026-04-15 [bug,Unable to reproduce] Connecting to private services through IP and port, unable to log in
- #2897 🔴 2026-04-26 [] A bug while accessing groups from another homeserver, while connection to my own homeserver is down
- #2933 🔴 2026-05-10 [] InvalidStateError and wipe.
- #2960 ✅ 2026-05-16 [bug] UI for logging in with existing account is confusing
- #3071 🔴 2026-06-07 [bug] GoException: no routes for location: /login
- #3199 🔴 2026-07-01 [bug] Apparent crash creating passphrase on IOS
- #3228 🔴 2026-07-08 [bug,Unable to reproduce] No text rendered with browser zoom
- #3250 ✅ 2026-07-14 [bug] Native OIDC-only homeservers (Continuwuity v26.6.0 and above) cannot be logged into, even with enableMatrixNativeOIDC enabled
- #3284 ✅ 2026-07-21 [] Back up error
- #3298 🔴 2026-07-22 [bug] Global profile avatar remains stale after a successful update

## build_ci
_2 issues — 0 open, 2 closed_

- #3229 ✅ 2026-07-08 [] Opened in error
- #3243 ✅ 2026-07-13 [] My chats are not working

## calls_voip
_2 issues — 2 open, 0 closed_

- #2677 🔴 2026-03-09 [enhancement] Support for matrix turnify
- #2922 🔴 2026-05-03 [enhancement] Add emergency password

## chat_timeline
_83 issues — 46 open, 37 closed_

- #2316 🔴 2025-11-06 [enhancement] Can we select default tab at startup?
- #2343 ✅ 2025-11-13 [enhancement] When will sliding sync (simplified sliding sync) be supported?
- #2346 🔴 2025-11-13 [bug] Links to higher position in the history are one-time use unless user change screen
- #2347 🔴 2025-11-13 [bug] When sent to older message and scrolling down, once Fluffychat needs to load more messages, it jumps at the bottom of what's loaded
- #2370 🔴 2025-11-18 [bug,Unable to reproduce] Font size is rendered bigger for HTML elements
- #2385 🔴 2025-11-23 [enhancement] Weblate: please disable buggy translation check
- #2393 ✅ 2025-11-26 [bug] Linebreaks in formatted html messages inconsistency with element
- #2394 🔴 2025-11-27 [bug] All videos are not working and not playing
- #2411 ✅ 2025-12-10 [bug] Message body (caption) not shown with video
- #2425 🔴 2025-12-13 [bug] Video files not getting compressed
- #2427 ✅ 2025-12-14 [] Error
- #2444 🔴 2025-12-19 [bug] E-Mail addresses break URLs / improper handling of the @ at sign?
- #2449 ✅ 2025-12-24 [] Fluffy Error
- #2462 ✅ 2026-01-02 [bug] Error sending video
- #2465 ✅ 2026-01-02 [] Fluffy chat
- #2468 🔴 2026-01-04 [bug] inline code snippets don't handle gt and lt
- #2470 🔴 2026-01-06 [bug] Verification failure
- #2474 🔴 2026-01-10 [bug] Can't send image if resolution is 1280x800 or smaller
- #2492 🔴 2026-01-23 [enhancement] [Feature Request] Copy/paste an image and send
- #2497 ✅ 2026-01-25 [bug] IOS Cannot send image
- #2501 🔴 2026-01-27 [bug] Answered-to messages are displayed twice above the answer, once as text, while "Formatted Messages" is off
- #2505 🔴 2026-01-28 [enhancement] Add Right‑to‑Left (RTL) Text Support in Message Composer
- #2506 🔴 2026-01-28 [bug] Links show through spoilers
- #2507 ✅ 2026-01-28 [] Problem with my flufy chat
- #2508 ✅ 2026-01-28 [] Technical issues with the app it keeps on loading non stop
- #2533 🔴 2026-02-04 [bug] Uploading media files (like images) takes a very long time since v2.4.0
- #2535 🔴 2026-02-05 [enhancement] Allow forwarding message to 5 users
- #2539 ✅ 2026-02-07 [bug] [Bug] Unable to send .heic files via "Send image" or "Send file"
- #2556 🔴 2026-02-12 [enhancement] Add an option to display the local user on the left in chat
- #2565 🔴 2026-02-13 [bug] Broken fonts on desktop Linux
- #2571 🔴 2026-02-15 [bug] Send message button won't appear on edit
- #2578 🔴 2026-02-17 [bug] Render the b html tag in some way
- #2585 🔴 2026-02-18 [bug] Some videos won’t work and doesn’t allow me to send pictures I take from my camera app
- #2595 🔴 2026-02-20 [bug] Replying with an image does not reply to a message
- #2646 🔴 2026-03-04 [bug] Server info fails to load for hosts that don't federtate
- #2674 ✅ 2026-03-09 [] Exception: http error response
- #2680 🔴 2026-03-10 [enhancement] Discord-style timestamps in messages
- #2684 ✅ 2026-03-10 [] Connecting to the server message
- #2686 🔴 2026-03-11 [enhancement] Send Later/Schedule Send
- #2706 🔴 2026-03-14 [bug] Location sharing fails with "403 Access blocked" from OpenStreetMap
- #2727 ✅ 2026-03-17 [bug] Problems and optimization suggestions
- #2728 🔴 2026-03-17 [bug,Needs upstream fix] URL sent by Element client includes trailing symbols
- #2729 🔴 2026-03-17 [enhancement] Swipe to right to close chat, swipe to left to reply
- #2731 ✅ 2026-03-18 [bug] Fluffychat does not include `m.mentions` in events without mentions
- #2754 🔴 2026-03-24 [bug] Android: caption/message text under an image is constrained to the image width instead of using normal message bubble width
- #2758 ✅ 2026-03-24 [] mr
- #2769 ✅ 2026-03-27 [bug] [ANDROID] top 4 issues: camera|chat|etc.
- #2820 ✅ 2026-04-04 [enhancement] Increase or make configurable message preview height for long [bot] messages
- #2822 ✅ 2026-04-05 [] Fluffycat difficulty
- #2835 🔴 2026-04-08 [bug] Wallpaper upload: non-image files (.mp4, .exe) cause generic "Oops something went wrong" error instead of proper validation message
- #2888 ✅ 2026-04-22 [enhancement] iOS 2FA autofill
- #2892 ✅ 2026-04-24 [enhancement] Option to Disable Auto-Accepting Invites
- #2899 🔴 2026-04-26 [bug] Messages with image attachments sometimes formatted narrowly
- #2900 ✅ 2026-04-26 [bug] Error message of file attachment download is silently inserted to the file
- #2901 🔴 2026-04-27 [] Enable voice message recording on Linux desktop
- #2918 ✅ 2026-05-02 [enhancement] Add Markdown Table Rendering Support in Android App
- #2923 ✅ 2026-05-03 [bug] Person who deleted a message is wrong in the rooms list
- #2937 ✅ 2026-05-12 [] idk... auf einmal Fehler.
- #2940 ✅ 2026-05-13 [] Error
- #2945 🔴 2026-05-15 [bug] fluffychat producing invalid mentions
- #2948 ✅ 2026-05-15 [] Fluffy chat
- #2975 🔴 2026-05-19 [] Software malfunction
- #2976 🔴 2026-05-19 [] Software bug
- #2978 🔴 2026-05-21 [] Not able to talk to my mentor
- #2984 🔴 2026-05-22 [bug] Unable to send or receve files
- #3017 🔴 2026-05-26 [bug] Loop/Glitch when clicking on group link for same group
- #3023 ✅ 2026-05-28 [bug] Font Size with Markdown Formatting should be equal to message text font size
- #3036 ✅ 2026-05-29 [bug] long messages are being cut off
- #3048 ✅ 2026-05-31 [enhancement] In-app image editor (crop, rotate, draw) before sending
- #3069 ✅ 2026-06-05 [] Fluffy chat
- #3080 ✅ 2026-06-10 [enhancement] Setting for choosing a language
- #3114 🔴 2026-06-16 [bug] AVIF support
- #3125 🔴 2026-06-18 [enhancement] Listen to voice messages in app on desktop
- #3146 ✅ 2026-06-22 [bug] missing scrolling option in overflowing end-to-end
- #3173 ✅ 2026-06-27 [enhancement] [FR] Add option to display sender name above chat messages
- #3209 🔴 2026-07-03 [enhancement] [Feature Request] Add text outline to names+timestamps in chat
- #3224 ✅ 2026-07-07 [enhancement] Add feature flag to just show large messages without the "Show More"
- #3244 🔴 2026-07-13 [bug] Vocals messages can't be heard if the receiver has an iphone (using whatsapp bridge)
- #3268 🔴 2026-07-17 [bug] Sending image results in PVT (iOS, HEIC)
- #3276 ✅ 2026-07-20 [enhancement] Resend confirmation code
- #3277 🔴 2026-07-20 [enhancement] Unified Inbox for multiple accounts?
- #3282 ✅ 2026-07-21 [enhancement] Feature request: Feature flag to not bring up the "Command invalid dialog"
- #3312 🔴 2026-07-24 [bug] minute long black screen on desktop startup

## e2ee_crypto
_90 issues — 55 open, 35 closed_

- #2322 🔴 2025-11-07 [enhancement] Limit unread rooms badge size
- #2323 🔴 2025-11-07 [bug] broken footnotes (markdown)
- #2329 🔴 2025-11-10 [bug] Video / Voice Calling does not work
- #2330 🔴 2025-11-10 [bug] Unable to fetch federation base uri
- #2331 ✅ 2025-11-10 [bug] Read receipts delayed
- #2332 ✅ 2025-11-10 [bug] Encryption notifcation not disappearing after verifcaiton.
- #2336 ✅ 2025-11-11 [bug] Highly CRITICAL: Loosing ALL private chats when SSO login expired. Fluffychat is deleting the private key to private chats!
- #2354 ✅ 2025-11-16 [bug] Password visible in delete device menu
- #2358 ✅ 2025-11-17 [bug] All Devices Renamed on update
- #2376 ✅ 2025-11-20 [bug] Switching screen orientation from landscape to portrait in settings result into a black screen and blocks navigation keys from responding
- #2405 ✅ 2025-12-04 [bug] [Desktop][Encryption]: Messages couldn't be decrypted
- #2424 ✅ 2025-12-13 [bug] Straight up dosnt work on linux desktop
- #2430 🔴 2025-12-15 [bug] Outgoing encrypted messages fail to decrypt on all non-vodozemac clients
- #2460 🔴 2026-01-01 [bug] Incorrect line breaks around <details> and <summary> HTML elements
- #2461 🔴 2026-01-01 [bug] <details> element automatically closes when scrolling
- #2466 🔴 2026-01-03 [bug] No message for cancelled verification
- #2475 🔴 2026-01-11 [bug] Loading FluffyChat "corrupts" unencrypted GNOME-keyring
- #2490 🔴 2026-01-22 [bug] 2.4.0 doesn't start on Librem 5
- #2504 🔴 2026-01-28 [bug] Recovery Error
- #2518 ✅ 2026-01-30 [] Recovery key not accepted logging in - ver. 2.4.0
- #2522 🔴 2026-02-01 [bug] Technical text on a verification cancel, making it confusing
- #2534 🔴 2026-02-04 [bug] extreme framerate drops
- #2548 🔴 2026-02-10 [enhancement] Option to only notify on first unread message
- #2550 🔴 2026-02-11 [bug] Spaces failing to load
- #2557 ✅ 2026-02-12 [bug,stale] Enabling chat backup using recovery key results in error
- #2560 ✅ 2026-02-12 [Needs more information,stale] Add score field to LLMFeedbackModel for human audit integration
- #2570 ✅ 2026-02-14 [bug] OpenStreetMap Policy violation when displaying location data
- #2572 🔴 2026-02-16 [enhancement] Add a keyboard shortcut to quit
- #2576 🔴 2026-02-16 [enhancement] Internal media library
- #2584 🔴 2026-02-18 [bug] When adding a new user, key reset resets the existing user's keys
- #2602 ✅ 2026-02-22 [bug] Interface display error when selecting the Esperanto language
- #2603 🔴 2026-02-23 [enhancement] Add a build-in translation button for multi-language conversations!
- #2630 🔴 2026-03-01 [bug] Setting up chat backup on second account does not work
- #2652 🔴 2026-03-05 [enhancement] Add Esc shortcut to close opened chat (return to chat list)
- #2673 🔴 2026-03-09 [bug] [Security] Plaintext Recovery Key in "Set up chat backup" Window
- #2685 ✅ 2026-03-10 [bug] Android app opens "Select a chat to share with" instead of Join dialog when opening Matrix room link
- #2704 🔴 2026-03-14 [bug,Needs upstream fix] [iOS] Voice messages sent as audio/mp4 instead of audio/ogg
- #2709 🔴 2026-03-15 [bug,Unable to reproduce] Back gesture with keyboard open closes chat instead
- #2711 ✅ 2026-03-15 [enhancement] [Question] - iOS push notifications message preview support
- #2717 ✅ 2026-03-16 [enhancement,stale] Allow disabling encryption by default in direct messages
- #2718 ✅ 2026-03-16 [bug] Can't start direct messages if server sets encryption room permissions value too high
- #2735 ✅ 2026-03-19 [bug] UnifiedPush notifications delayed
- #2736 🔴 2026-03-20 [bug] Android foldable UX is inaccessible due to device DPI
- #2745 🔴 2026-03-21 [bug,Unable to reproduce] messages above a ogv embed do not show up (including the ogv embed itself)
- #2748 ✅ 2026-03-22 [enhancement] feat: add Dockerfile.web for self-contained web build
- #2764 🔴 2026-03-26 [enhancement] feat: Add notification backend settings.
- #2766 ✅ 2026-03-26 [enhancement] [ANDROID] Feature 9 requests and UI/UX: amoled theme \  Media in replies \ etc
- #2784 ✅ 2026-03-29 [bug] Send on Enter iOS issue
- #2785 🔴 2026-03-29 [bug] Bug: Issue with typing in textbox with Android Font Size, Display Size set to Max in accessibility settings along with using a keyboard with the height set to higher than typical.
- #2789 🔴 2026-03-29 [bug] Contacts NOT shown with their display name on app start
- #2791 ✅ 2026-03-30 [bug] Opening matrix.to links opens share page instead of giving user choice to join room
- #2809 🔴 2026-04-01 [bug,Needs upstream fix] 100% CPU usage of one core when animated room avatar onscreen
- #2813 🔴 2026-04-02 [bug] Cannot change password on Android app
- #2818 🔴 2026-04-04 [bug] FluffyChat 2.5.1: Unable to decrypt file
- #2819 🔴 2026-04-04 [enhancement] feat: Add configurable homeserver list URL via config.json
- #2826 🔴 2026-04-06 [enhancement] unlock pin suggestion
- #2830 🔴 2026-04-07 [enhancement] Encrypted Voice Calls
- #2851 ✅ 2026-04-11 [bug] No notifications from Google Play when ntfy installed
- #2855 🔴 2026-04-12 [bug] Wrong pin code entry results in being unable to delete a digit and enter it Again
- #2857 ✅ 2026-04-13 [enhancement] Support for MSC4028
- #2871 🔴 2026-04-16 [bug] Chat backup keys never work!
- #2872 🔴 2026-04-16 [enhancement] Support for io.element.e2ee option in .well-known
- #2877 ✅ 2026-04-18 [bug] VS Code -  Failed to compile application. Exited (1)
- #2881 🔴 2026-04-20 [enhancement] Support for Intel Macs?
- #2890 ✅ 2026-04-24 [bug] iPhone 6 crash
- #2909 ✅ 2026-04-29 [bug] windows 版本打包有一个问题 就是'libsqlcipher.dll 压根没有
- #2914 ✅ 2026-05-01 [Unable to reproduce] Local notification triggered for every message edit event (m.replace)
- #2964 🔴 2026-05-17 [bug] Pre-release v2.6.0 APK (build 3553) has lower version code than stable v2.5.1 Play Store build (build 6476)
- #2982 ✅ 2026-05-22 [bug] Google Play Store: FluffyChat Not Supported on Samsung Galaxy A55 (2024)
- #2996 🔴 2026-05-24 [bug] Login and Registration failure in restricted internet connection.
- #3045 ✅ 2026-05-30 [enhancement] Add SSO login button support to FluffyChat Web
- #3047 🔴 2026-05-31 [] Chat-Backup with Recovery-Key not possible
- #3090 🔴 2026-06-11 [enhancement] Managed App Configuration for MDM integration
- #3097 ✅ 2026-06-12 [bug] Notifications on iOS only show content when in the application
- #3108 🔴 2026-06-14 [bug] List of Groups / Spaces doesn't update correctly
- #3137 🔴 2026-06-21 [bug] Voice messages use Bluetooth SCO (narrowband) when headset connected
- #3138 🔴 2026-06-21 [bug] Unable to see previous chat history, no working way to insert a key from another client
- #3140 ✅ 2026-06-21 [enhancement] Please add an option to hide the new "unverified devices in the chat" message
- #3141 🔴 2026-06-21 [bug] "Send image" is opening file picker instead of media (photo/video) picker
- #3158 🔴 2026-06-24 [bug] "One of your devices is not verified" banner reappears on screen rotation
- #3185 🔴 2026-06-29 [enhancement] Configuration option to hide (or put somewhere less prominent again) the "unverified devices in the chat" message
- #3189 🔴 2026-06-30 [bug] Unable to decrypt redacted messages (+ issue with threads in those cases)
- #3212 🔴 2026-07-04 [bug] FluffyChat automatically selects ntfy as UnifiedPush distributor with no way to change it
- #3213 ✅ 2026-07-04 [bug] Unable to view "Last Active" / presence information since v2.7.2
- #3214 🔴 2026-07-05 [bug] Open file after download not working
- #3231 🔴 2026-07-08 [bug] Unified Push don't register when 2 instance of ntfy are installed on the Android device
- #3275 🔴 2026-07-19 [bug] Editing gesture back exit edit but keep whole message
- #3283 🔴 2026-07-21 [] My fluffy chat is giving me problems
- #3292 ✅ 2026-07-21 [] De-authed from FluffyChat, then error message on log in
- #3295 ✅ 2026-07-22 [bug] User logged out after upgrade on iOS

## emoji_stickers
_22 issues — 20 open, 2 closed_

- #2438 🔴 2025-12-18 [bug] An image's caption should be displayed in the room list instead of always "[Profile name] sent an image"
- #2445 🔴 2025-12-19 [bug] Please don't render blockquotes as cursive.
- #2484 🔴 2026-01-17 [bug] When deleting an emoticon, incorrect image is removed
- #2491 🔴 2026-01-22 [enhancement] Make sticker size a toggleable setting
- #2500 🔴 2026-01-27 [enhancement] Add an option to deactivate emoji-autocompletion for the text-input in chats
- #2543 🔴 2026-02-09 [enhancement] Add multi word suppor for text reactions
- #2547 🔴 2026-02-10 [bug] Cannot verify account.
- #2559 🔴 2026-02-12 [bug] Custom emoji in .webp format have black backgrounds
- #2579 🔴 2026-02-17 [bug] Deleted emotes/emojis won't display again
- #2594 🔴 2026-02-20 [bug] Cannot select emoji when sending an image
- #2598 🔴 2026-02-21 [bug] Emoji picker enforces addition of ZWJ and U+2640/2642
- #2658 🔴 2026-03-05 [enhancement] Save stickers you are sent
- #2713 ✅ 2026-03-16 [enhancement] Add a folder based system for chat organization.
- #2852 ✅ 2026-04-12 [enhancement] Support a .deb for aarch (for Asahi linux - Debian Bananas users)
- #2862 🔴 2026-04-13 [enhancement] Replying stickers with others stickers
- #2979 🔴 2026-05-21 [bug] flatpak build missing emoji
- #3163 🔴 2026-06-26 [enhancement] [FR] sticker chooser improvements
- #3164 🔴 2026-06-26 [bug] [stickers] importing declines non-latin chars in names
- #3165 🔴 2026-06-26 [bug] text reactions get cut off after first letter
- #3181 🔴 2026-06-28 [bug] The emoji/sticker selection panel is too high.
- #3272 🔴 2026-07-19 [bug] Predictive back gestures causes windows like chat and settings close even when a popup is present
- #3322 🔴 2026-07-26 [bug] Sticker selection window too small

## localization
_1 issues — 1 open, 0 closed_

- #2510 🔴 2026-01-28 [enhancement] Date translations

## media_files
_32 issues — 16 open, 16 closed_

- #2357 ✅ 2025-11-17 [enhancement] Metadata removal
- #2429 🔴 2025-12-14 [bug] Design is broken in Firefox
- #2459 ✅ 2025-12-31 [] FluffyChat
- #2482 🔴 2026-01-16 [bug] I can't view fluffychat groups
- #2488 🔴 2026-01-21 [enhancement] AppImage package
- #2495 🔴 2026-01-23 [bug] pressing back to close image, closes chat
- #2532 🔴 2026-02-03 [bug] Bug report
- #2538 🔴 2026-02-07 [bug] [Bug] On the Share screen, the Forward button is partially covered by the navigation buttons.
- #2588 🔴 2026-02-18 [enhancement] Say 'Hide events' when state list expanded
- #2591 🔴 2026-02-19 [bug] Error when trying to attach a file
- #2592 ✅ 2026-02-19 [bug] FluffyChat tries to delete all files in a system-wide temporary directory
- #2605 ✅ 2026-02-23 [bug] Tenor gifs not supported on FluffyChat
- #2626 🔴 2026-02-28 [enhancement] MSC4133 custom profile fields
- #2687 🔴 2026-03-11 [enhancement] Unable to paste images from clipboard on Linux and web
- #2712 ✅ 2026-03-15 [] Mr
- #2721 ✅ 2026-03-16 [] Mr CHRISTOPHER MQADI
- #2765 🔴 2026-03-26 [bug,Needs upstream fix] Fails when launched on a system which OpenRC booted.
- #2772 ✅ 2026-03-27 [bug] When will the call function be available？
- #2795 ✅ 2026-03-30 [bug] 1to1 Chats are displayed as Empty Rooms
- #2887 ✅ 2026-04-22 [enhancement] Media Preview || Hide Images/ Videos etc.
- #2912 🔴 2026-04-30 [bug] Unusually long startup times
- #2946 ✅ 2026-05-15 [] Android App
- #2972 🔴 2026-05-19 [] Server issues and bug
- #2983 🔴 2026-05-22 [bug] App Crashes when attempting to open a link (Flat Pak
- #3025 ✅ 2026-05-28 [bug] Non-fatal error when using iOS's Share feature
- #3038 ✅ 2026-05-29 [enhancement] change default behaviour clicking on pdf files
- #3044 🔴 2026-05-30 [enhancement] Background colours of menu and chat list may be different
- #3051 ✅ 2026-05-31 [bug] Fullscreen image view does not close on back gesture on android
- #3150 ✅ 2026-06-22 [bug] some UI texts are not displayed after upgrading 2.7.0
- #3293 ✅ 2026-07-22 [] Abbruch
- #3319 🔴 2026-07-25 [bug] Window Control Buttons Have Poor Visibility in Dark Mode on Fedora Linux (KDE)
- #3331 ✅ 2026-07-29 [bug] broken: Open file after download via button

## other
_34 issues — 5 open, 29 closed_

- #2371 ✅ 2025-11-18 [] Mierda
- #2423 ✅ 2025-12-13 [] I CAN'T CONNECT TO THE SERVER
- #2428 ✅ 2025-12-14 [] FluffyChat is Slow
- #2464 ✅ 2026-01-02 [] My fluffy chat has problems
- #2483 ✅ 2026-01-16 [enhancement] HBI#✓§=¥€
- #2489 ✅ 2026-01-22 [] [Просьба] как я могу скрыть свою информацию?
- #2498 ✅ 2026-01-26 [] No connection
- #2503 ✅ 2026-01-28 [] Miss
- #2530 ✅ 2026-02-03 [] majolampumeh29@gmail.com
- #2551 ✅ 2026-02-11 [] I have a bug on my fluffy chat it disburbed me
- #2552 ✅ 2026-02-11 [] Bug
- #2607 ✅ 2026-02-23 [] Mrs RN Gwambe
- #2608 ✅ 2026-02-23 [] R.N Gwambe
- #2675 ✅ 2026-03-09 [] Wellingtonhleza0@gmail.com
- #2695 ✅ 2026-03-13 [] Thabisile
- #2734 ✅ 2026-03-19 [] S A Gumede
- #2817 🔴 2026-04-04 [enhancement] Copy Access Token
- #2823 ✅ 2026-04-05 [] Toritoris
- #2850 🔴 2026-04-11 [enhancement] live/typewriter animation
- #2913 ✅ 2026-04-30 [] Bug issue
- #2973 ✅ 2026-05-19 [] Slow service
- #2974 ✅ 2026-05-19 [] Mrs
- #3075 🔴 2026-06-08 [enhancement] Url Previews/Embeds
- #3179 ✅ 2026-06-28 [] Vv
- #3197 ✅ 2026-07-01 [] Need assistance
- #3216 ✅ 2026-07-06 [] Passphrase
- #3217 ✅ 2026-07-06 [] Correct username
- #3223 ✅ 2026-07-07 [] TH
- #3238 ✅ 2026-07-11 [] Mr Lukhele 
- #3252 ✅ 2026-07-14 [] MKLOLA
- #3279 🔴 2026-07-20 [enhancement] Share live location
- #3286 ✅ 2026-07-21 [] Mr
- #3318 🔴 2026-07-25 [] Anonymous closure, asynchronous  suspension
- #3333 ✅ 2026-07-29 [] Bug

## platform
_15 issues — 3 open, 12 closed_

- #2319 ✅ 2025-11-07 [bug] fluffychat won't load (at browser side)
- #2388 ✅ 2025-11-24 [bug] [MOBILE] PIN WITH LEADING OR TRAILING ZEROS DOESN'T WORK
- #2493 ✅ 2026-01-23 [bug] FluffyChat v2.4.1 reports as v2.4.0
- #2509 ✅ 2026-01-28 [bug] fluffychat patch version reports as the previous minor version
- #2523 🔴 2026-02-02 [bug] FluffyChat 2.4.1 Web won't load
- #2525 ✅ 2026-02-02 [enhancement] region lock on mobile apple/android
- #2720 ✅ 2026-03-16 [bug] Android version code of 2.5.0-rv1 is lower than 2.4.0
- #2738 ✅ 2026-03-20 [bug,Help needed] App icon is Wayland default icon in alt-tab switcher
- #2777 ✅ 2026-03-28 [bug] Clicking "log out" then pressing system back button on confirmation prompt causes a log out
- #2884 🔴 2026-04-21 [bug,Needs upstream fix] Use System Long-Press Delay On Android
- #3059 ✅ 2026-06-02 [enhancement] Danish as supported language
- #3143 ✅ 2026-06-22 [bug] fluffy.chat domain doesn't work or even exist.
- #3190 ✅ 2026-06-30 [bug] Privacy button in settings menu leads to 404
- #3234 🔴 2026-07-09 [enhancement,Needs upstream fix] Follow system settings for cursor blinking or add a setting to disable it
- #3265 ✅ 2026-07-17 [bug] Settings privacy link redirects to non-existent URL

## push_notifications
_41 issues — 20 open, 21 closed_

- #2320 🔴 2025-11-07 [bug] "Push notifications not available" dialog keeps showing regardless of "do not show again" (Android)
- #2324 ✅ 2025-11-07 [bug] AGPL is an inappropriate license for client-side software
- #2348 ✅ 2025-11-14 [test] Test Report v2.3.0
- #2372 ✅ 2025-11-19 [bug] Unable to start flatpak from 2.3.0; can't find libwebkit2gtk-4.1.so.0
- #2374 ✅ 2025-11-20 [bug] "Push notifications not available" reappear on every screen orientation change if only dismissed
- #2387 ✅ 2025-11-23 [bug] Notifications don’t work (iPhone)
- #2414 ✅ 2025-12-10 [bug] no push notifications [Android, F-Droid]
- #2487 ✅ 2026-01-18 [test] Test Report v2.4.0
- #2502 ✅ 2026-01-28 [test] Test Report
- #2511 🔴 2026-01-29 [bug] Changelog is out of date
- #2583 🔴 2026-02-18 [test] Test Report
- #2590 🔴 2026-02-19 [enhancement] feat: Add macOS desktop notification support
- #2615 🔴 2026-02-25 [bug] Session lost after clicking on notification on android
- #2732 🔴 2026-03-18 [test] Test Report v2.5.0
- #2812 ✅ 2026-04-02 [bug] Notifications not working after switching from F-Droid app version to Play Store version
- #2846 🔴 2026-04-10 [bug] Character escaping everywhere
- #2856 ✅ 2026-04-13 [bug,Unable to reproduce] Flatpak: Huge User Interface with unclickable buttons on hi-dpi screen
- #2861 ✅ 2026-04-13 [bug] Content on notifications are not being showed.
- #2874 🔴 2026-04-17 [enhancement] Add a way to list threads
- #2878 ✅ 2026-04-18 [enhancement] Synchronization interval option for message notifications - Android
- #2919 🔴 2026-05-02 [enhancement] Split personal and room notifications
- #2963 ✅ 2026-05-17 [enhancement] New random ideas
- #2989 ✅ 2026-05-23 [test] Test Report v2.6.0
- #3042 🔴 2026-05-30 [bug,Help needed] Crash in libsqlcipher.so due to MTE violation (SIGSEGV_MTESERR)
- #3057 🔴 2026-06-02 [bug] notifications don't have content on android
- #3081 ✅ 2026-06-10 [test] Test Report
- #3091 ✅ 2026-06-11 [test] Test Report
- #3099 ✅ 2026-06-12 [test] Test Report
- #3124 ✅ 2026-06-18 [test] Test Report 2.7.0
- #3130 🔴 2026-06-19 [bug,Unable to reproduce] Notifications for redacted events when they're hidden in settings
- #3167 🔴 2026-06-26 [bug] notifications dont get cancelled when messages have been read
- #3182 🔴 2026-06-29 [enhancement] [FR] Option to show unread count instead of unread dot
- #3241 🔴 2026-07-12 [bug] FluffyChat no longer sending notifications
- #3253 ✅ 2026-07-14 [test] Test Report 2.8.0
- #3254 🔴 2026-07-14 [] Error after update from GitHub to version rc2.8.0-0
- #3278 ✅ 2026-07-20 [] crash on startup 2.8.0
- #3296 🔴 2026-07-22 [bug] Ghost Notification Badge after last update
- #3303 🔴 2026-07-23 [bug] Android: FlutterJNI is not attached to native.
- #3308 ✅ 2026-07-24 [] PushNotification Error
- #3313 🔴 2026-07-24 [bug] "😭 Oh no."
- #3334 🔴 2026-07-29 [] some Client Exeption with Socket Exception

## search_filter
_13 issues — 12 open, 1 closed_

- #2452 🔴 2025-12-26 [bug] Uses up battery with high cpu usage when input line has the focus (macos)
- #2476 🔴 2026-01-11 [bug] No notifications on mobile Linux while room is active
- #2512 🔴 2026-01-29 [bug] sharing a screenshot directly after it was taken shows an error although it does work
- #2524 🔴 2026-02-02 [bug] Pre-edit messages show in chat search
- #2563 🔴 2026-02-13 [enhancement] no read status of messages
- #2667 🔴 2026-03-06 [Unable to reproduce] Something went wrong
- #2783 🔴 2026-03-28 [bug] focussing text input field blocks main thread for 10s of seconds on Linux
- #2863 ✅ 2026-04-14 [enhancement] Add support to make accounts on homeservers that require registration tokens.
- #3037 🔴 2026-05-29 [enhancement] remember scroll position when using threads
- #3067 🔴 2026-06-04 [bug] Android/Web: freshly opened app does not pull display names
- #3264 🔴 2026-07-17 [enhancement] Scheduled Messaging Support
- #3302 🔴 2026-07-23 [bug] Mixed RTL/LTR messages are rendered in the wrong order
- #3320 🔴 2026-07-26 [enhancement] Merge "Send image" with "Send video" in open unified media picker

## spaces_rooms
_21 issues — 18 open, 3 closed_

- #2375 🔴 2025-11-20 [bug] Landscape layout on phone can have usability issues and change on some events
- #2378 🔴 2025-11-21 [bug] space preview doesn't update names or room icons
- #2417 🔴 2025-12-11 [bug] Inconsistent unread count for spaces
- #2426 🔴 2025-12-14 [bug] Spaces only show a limited number of rooms
- #2553 🔴 2026-02-11 [bug] Unable to see subspaces in a given space
- #2555 🔴 2026-02-11 [enhancement] Add way to move Groups up/down in Spaces
- #2566 ✅ 2026-02-13 [enhancement] [FluffyChat Web] Add ability to resize rooms sidebar
- #2582 🔴 2026-02-18 [bug] Code blocks don’t use a monospace font
- #2589 🔴 2026-02-19 [enhancement] sub-themes
- #2664 🔴 2026-03-06 [bug] `/members?` endpoint spammed by web app when room homeserver != user homeserver
- #2708 🔴 2026-03-14 [bug] Unable to join #fluffychat:matrix.org
- #2759 🔴 2026-03-25 [enhancement] Build-in media player is not working on Linux.
- #2763 ✅ 2026-03-25 [enhancement] Bundle/group notifications
- #2776 🔴 2026-03-28 [enhancement] Add the ability to set default chat filter on app home
- #2787 🔴 2026-03-29 [enhancement] Default chat list filter
- #2788 🔴 2026-03-29 [enhancement] Exclude chats part of spaces in "All" (like Element Web/Desktop)
- #2837 🔴 2026-04-09 [bug,Unable to reproduce] Occasionally group chats disappear from the chats section and display a gray box
- #2864 🔴 2026-04-14 [bug] Cannot exit the room entering window pop-up
- #3267 ✅ 2026-07-17 [bug] Spaces sidebar cannot be collapsed if open and no spaces are joined
- #3289 🔴 2026-07-21 [bug] HTML formatted body whitespace is rendered visibly
- #3299 🔴 2026-07-22 [enhancement] Option for resizing chat Avatar on chat screen

## ui_theme
_10 issues — 8 open, 2 closed_

- #2392 🔴 2025-11-26 [enhancement] Make a proper gif support for wallpaper [iPhone]
- #2436 🔴 2025-12-17 [enhancement] [Volunteer] Windows native build testing & packaging assistance
- #2453 🔴 2025-12-27 [enhancement] Hide app content in app switcher/app overview screen
- #2499 🔴 2026-01-27 [enhancement] Publish new versions of FluffyChat on TestFlight
- #2606 ✅ 2026-02-23 [] Mrs
- #2827 🔴 2026-04-06 [enhancement] Nicknames
- #3098 🔴 2026-06-12 [] [BUG]: Error Widget
- #3120 ✅ 2026-06-17 [bug] FluffyChat web's design is too isolated, browser accessibility becomes void
- #3139 🔴 2026-06-21 [bug] Updating to 2.7.0 fails after update to 2.6.0 was fine
- #3332 🔴 2026-07-29 [bug] [Android] Crash on colors change

