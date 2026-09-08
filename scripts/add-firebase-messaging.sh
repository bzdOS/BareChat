#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2019-Present Christian Kußowski
# SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# NON-FUNCTIONAL — kept for reference only.
#
# Upstream FluffyChat used this script to opt into Google Firebase Cloud
# Messaging: it added the `fcm_shared_isolate` package, uncommented the Android
# `FcmPushService`, and un-commented `//<GOOGLE_SERVICES>`-marked lines in the
# Dart push layer. None of those targets survive in BareChat:
#
#   * lib/utils/background_push.dart          — deleted during the Rust rewrite
#   * the //<GOOGLE_SERVICES> markers         — gone with it (grep finds none)
#   * android/.../chat/fluffy/fluffychat/     — moved to .../im/barechat/
#   * fcm_shared_isolate                      — not referenced from Dart at all
#
# android/app/src/main/kotlin/im/barechat/FcmPushService.kt still exists but is
# entirely commented out and has no Dart counterpart, so uncommenting it would
# produce a service nothing ever talks to.
#
# BareChat's push implementation is UnifiedPush-only:
# lib/barechat/app/push_usecase.dart + lib/barechat/app/http_pusher.dart, using
# UnifiedPush's gateway-discovery convention. Re-adding FCM means writing a
# second push transport against that use case, not running a patch script.
#
# This script therefore refuses to run rather than half-patching the tree.

cat >&2 <<'***REMOVED***'
add-firebase-messaging.sh does nothing: the FCM opt-in path was removed when
BareChat replaced the Dart Matrix SDK with matrix-rust-sdk.

BareChat uses UnifiedPush for push notifications (no Google Play Services
required). See lib/barechat/app/push_usecase.dart, and the push notification
section of PRIVACY.md.

Nothing was changed.
***REMOVED***
exit 1
