// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The one reminder store and clock of the process, backed by the app's local
// notifications plugin. The agent chat's tools and the start-up restore share
// it: the timers of the timer path live in the scheduler, so a second instance
// would not know them.
import 'dart:io' show Platform;

import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/agent/domain/reminders.dart';
import 'package:barechat/barechat/domain/notification_strings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

/// The Android channel of reminder notifications.
const String kReminderChannelId = 'agent_reminders';

/// [ReminderBackend] over the app's `FlutterLocalNotificationsPlugin`
/// singleton. It never calls `initialize()`: PushUseCase does that once and
/// registers the tap handler; a second call would overwrite it (REQ-PLAT-034).
/// The notification carries no payload, so a tap only opens the app: the tap
/// handler reads a payload as a room id.
class PluginReminderBackend implements ReminderBackend {
  PluginReminderBackend({FlutterLocalNotificationsPlugin? plugin})
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;

  /// iOS, macOS and Android schedule in the system. Linux has no scheduling in
  /// the plugin and Windows needs an app identity the plain build lacks.
  @override
  bool get schedulesInOs =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS);

  @override
  Future<bool> notificationsAllowed() async {
    try {
      if (Platform.isAndroid) {
        return await _plugin
                .resolvePlatformSpecificImplementation<
                  AndroidFlutterLocalNotificationsPlugin
                >()
                ?.areNotificationsEnabled() ??
            true;
      }
      if (Platform.isIOS) {
        final o = await _plugin
            .resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin
            >()
            ?.checkPermissions();
        return o?.isEnabled ?? true;
      }
      if (Platform.isMacOS) {
        final o = await _plugin
            .resolvePlatformSpecificImplementation<
              MacOSFlutterLocalNotificationsPlugin
            >()
            ?.checkPermissions();
        return o?.isEnabled ?? true;
      }
    } catch (e) {
      // Cannot tell: try; a refusal by the system is reported by schedule().
      AgentLog.error(
        'PluginReminderBackend',
        'permission_check_failed',
        cause: e,
        fields: {'detail': '$e'},
      );
    }
    return true;
  }

  Future<NotificationDetails> _details(L10n l10n) async => NotificationDetails(
    android: AndroidNotificationDetails(
      kReminderChannelId,
      l10n.agentReminderChannelName,
      channelDescription: l10n.agentReminderChannelDescription,
      importance: Importance.high,
      priority: Priority.high,
    ),
    iOS: const DarwinNotificationDetails(presentAlert: true, presentSound: true),
    macOS: const DarwinNotificationDetails(
      presentAlert: true,
      presentSound: true,
    ),
    linux: const LinuxNotificationDetails(),
  );

  @override
  Future<void> schedule(int id, String title, DateTime when) async {
    final l10n = await loadNotificationL10n();
    await _plugin.zonedSchedule(
      id: id,
      // An instant, not a wall-clock time: UTC needs no zone database.
      scheduledDate: tz.TZDateTime.from(when, tz.UTC),
      notificationDetails: await _details(l10n),
      // Inexact: exact alarms need a permission the user must grant by hand on
      // Android 14+. A reminder may come a few minutes late in doze.
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      title: l10n.agentReminderNotificationTitle,
      body: title,
    );
  }

  @override
  Future<void> show(int id, String title) async {
    final l10n = await loadNotificationL10n();
    await _plugin.show(
      id: id,
      title: l10n.agentReminderNotificationTitle,
      body: title,
      notificationDetails: await _details(l10n),
    );
  }

  @override
  Future<void> cancel(int id) => _plugin.cancel(id: id);

  @override
  Future<Set<int>> pendingIds() async => {
    for (final r in await _plugin.pendingNotificationRequests()) r.id,
  };
}

/// The process-wide reminder store and scheduler.
class AgentReminders {
  AgentReminders._();
  static final AgentReminders instance = AgentReminders._();

  final ReminderStore store = ReminderStore();
  late final ReminderScheduler scheduler = ReminderScheduler(
    PluginReminderBackend(),
    onFired: (id) async {
      await store.remove(id);
    },
  );

  /// Puts the upcoming reminders back on the clock; call once the
  /// notifications plugin is initialised. Never throws.
  Future<void> restore() async {
    final state = store.records.unavailable;
    await restoreReminders(store, scheduler);
    if (!state.value) return;
    // The reminders were not reachable: the first call that reaches them puts
    // them on the clock.
    void again() {
      if (state.value) return;
      state.removeListener(again);
      restore();
    }

    state.addListener(again);
  }
}
