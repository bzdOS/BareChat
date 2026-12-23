// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SHOWN_NOTIFICATIONS
/// purpose: Ask the Linux notification plugin to dismiss only what was shown.
///
/// `flutter_local_notifications_linux` rewrites its storage file with
/// `writeAsStringSync` on the caller's isolate on every `cancel`, also when
/// there is nothing to remove. A room cancels its notification each time it
/// is opened, so under a busy disk the window stood still on every open.
/// The ids shown are kept in the preferences, so a notification left by an
/// earlier run is still dismissed. Other platforms go straight to the plugin.
// END_SHOWN_NOTIFICATIONS

// START_SHOWN_NOTIFICATIONS_DECL
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
// END_SHOWN_NOTIFICATIONS_DECL

const String shownNotificationsKey = 'shown_notification_ids';

/// purpose: Record that notification [id] is about to be shown.
Future<void> noteNotificationShown(int id) async {
  if (defaultTargetPlatform != TargetPlatform.linux) return;
  final prefs = await SharedPreferences.getInstance();
  final ids = prefs.getStringList(shownNotificationsKey) ?? const [];
  if (ids.contains('$id')) return;
  await prefs.setStringList(shownNotificationsKey, [...ids, '$id']);
}

/// purpose: Run [cancel] for notification [id] if it can be on screen.
/// Outside Linux [cancel] runs at once, without a turn of the event loop.
Future<void> cancelShownNotification(int id, Future<void> Function() cancel) {
  if (defaultTargetPlatform != TargetPlatform.linux) return cancel();
  return _cancelRecorded(id, cancel);
}

Future<void> _cancelRecorded(int id, Future<void> Function() cancel) async {
  final prefs = await SharedPreferences.getInstance();
  final ids = prefs.getStringList(shownNotificationsKey) ?? const [];
  if (!ids.contains('$id')) return;
  await prefs.setStringList(shownNotificationsKey, [
    for (final shown in ids)
      if (shown != '$id') shown,
  ]);
  await cancel();
}
