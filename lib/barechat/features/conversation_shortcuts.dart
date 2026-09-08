// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-PLAT-031: publish/remove the Android dynamic "conversation" shortcut
/// that a room notification's `shortcutId` (see sync_usecase.dart's
/// `_showRoomNotification`) needs in order for Android to actually *offer*
/// bubbling/Priority Conversation treatment for that notification —
/// `shortcutId` alone, referencing a shortcut that doesn't exist, is a
/// documented no-op rather than a crash, which is exactly why this class
/// mirrors [ScreenSecurity]'s shape: a tiny MethodChannel wrapper, Android-
/// only via [defaultTargetPlatform], best-effort/no-op everywhere else
/// (including under `flutter test`'s mocked engine). See
/// android/app/src/main/kotlin/im/barechat/MainActivity.kt's
/// `im.barechat/shortcuts` channel for the native
/// `ShortcutManagerCompat.pushDynamicShortcut`/`removeLongLivedShortcuts`
/// calls this wraps.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class ConversationShortcuts {
  static const MethodChannel _channel = MethodChannel('im.barechat/shortcuts');

  /// Publish (or refresh) the dynamic, long-lived shortcut for [roomId] so
  /// Android recognizes this conversation as bubble-eligible. [shortLabel]/
  /// [longLabel] are the shortcut's launcher-visible names (the room's
  /// title, same as the notification's own title); [personName] is the
  /// `Person` attached to the shortcut — reuses the same short sender name
  /// [SyncUseCase.messagingStyleFor]'s per-message `Person`s already use
  /// (`_shortSenderName`), rather than resolving a separate identity native-
  /// side; [personIcon] is the already-resolved room-avatar bytes
  /// (`_avatarBytes`) reused as-is, rather than fetching it again in
  /// Kotlin.
  static Future<void> publish({
    required String roomId,
    required String shortLabel,
    String? longLabel,
    required String personName,
    Uint8List? personIcon,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>('publishConversationShortcut', {
        'roomId': roomId,
        'shortLabel': shortLabel,
        'longLabel': longLabel ?? shortLabel,
        'personName': personName,
        'personIcon': personIcon,
      });
    } catch (_) {
      // Best-effort, same rationale as ScreenSecurity.apply: never let a
      // platform-channel failure surface as a notification/sync error.
    }
  }

  /// Remove [roomId]'s long-lived shortcut — call when a room is left or
  /// forgotten so a stale shortcut doesn't keep offering bubbling for a
  /// conversation that no longer exists.
  static Future<void> remove(String roomId) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>('removeConversationShortcut', roomId);
    } catch (_) {
      // Best-effort, same rationale as publish above.
    }
  }
}
