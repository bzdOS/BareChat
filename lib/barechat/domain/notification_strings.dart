// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:ui' show PlatformDispatcher;

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/features/locale_resolution.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Category id shared with `PushUseCase.kMessageNotificationCategoryId`.
const String kNotificationMessageCategoryId = 'bc_message';

// START_QUIET_DARWIN_SETTINGS
// purpose: the only Darwin init settings the app passes to `initialize()`.
// intent: with the plugin's default request flags `initialize()` shows the OS permission prompt and completes only when a person answers it, which held app start-up; the ask belongs to `PushUseCase.ensurePermissionAsked` after login.
// input: notification categories.
// output: settings with every permission request off.
// sideEffects: none.
DarwinInitializationSettings quietDarwinInitializationSettings(
  List<DarwinNotificationCategory> categories,
) => DarwinInitializationSettings(
  requestAlertPermission: false,
  requestSoundPermission: false,
  requestBadgePermission: false,
  notificationCategories: categories,
);
// END_QUIET_DARWIN_SETTINGS

/// purpose: Whether a notification says nothing of what was written and offers
/// no action: the app lock is on. A background isolate has not loaded the app's
/// state, so the stored switch is read as well.
Future<bool> notificationsLocked() async {
  if (AppState().appLockEnabled) return true;
  try {
    final p = await SharedPreferences.getInstance();
    return p.getBool('app_lock_enabled') ?? false;
  } catch (_) {
    return false;
  }
}

/// purpose: Load [L10n] for the app's active locale without a BuildContext
/// (notifications are built from sync/push code, possibly with no widget tree
/// at all, and no WidgetsBinding in a background isolate): the in-app
/// language override when set, otherwise the device locale, resolved the same
/// way the UI resolves it.
Future<L10n> loadNotificationL10n() {
  final stored = AppState().locale;
  final locale =
      (stored.isEmpty
          ? null
          : localeFromStoredCode(stored, L10n.supportedLocales)) ??
      resolveAppLocale(
        PlatformDispatcher.instance.locales,
        L10n.supportedLocales,
      );
  return L10n.delegate.load(locale);
}

/// purpose: The iOS/macOS quick-action category (Reply / Mark as read) with
/// titles in [l10n]'s language. The reply action must carry a placeholder:
/// macOS force-unwraps it when the plugin registers the category.
List<DarwinNotificationCategory> darwinMessageCategories(L10n l10n) => [
  DarwinNotificationCategory(
    kNotificationMessageCategoryId,
    actions: [
      DarwinNotificationAction.text(
        'reply',
        l10n.reply,
        buttonTitle: l10n.send,
        placeholder: l10n.notificationActionReplyInputLabel,
      ),
      DarwinNotificationAction.plain(
        'mark_read',
        l10n.markAsRead,
      ),
    ],
  ),
];

typedef NotificationInitStrings = ({
  List<DarwinNotificationCategory> categories,
  String openApp,
});

/// Test seam: replaces the init-time string load. Null in production.
@visibleForTesting
Future<NotificationInitStrings> Function()? notificationInitStringsOverride;

/// purpose: Strings the plugin needs once at `initialize()` time: the Darwin
/// quick-action categories and the Linux default action name, in the active
/// locale. Notification text itself is loaded lazily per notification.
Future<NotificationInitStrings> loadNotificationInitStrings() async {
  final override = notificationInitStringsOverride;
  if (override != null) return override();
  final l10n = await loadNotificationL10n();
  return (
    categories: darwinMessageCategories(l10n),
    openApp: l10n.notificationActionOpenApp,
  );
}
