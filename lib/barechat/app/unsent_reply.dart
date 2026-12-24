// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/app/account_drafts.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/app/notification_target.dart';
import 'package:barechat/barechat/domain/notification_strings.dart';

const _kind = 'unsent_reply';

/// Where 0.7.1 kept them.
const _oldPrefsKey = 'unsent_replies';

/// Account, room and text of each, oldest first.
Future<Map<String, String>> _kept() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  await DeviceRecords.instance.movePrefs(prefs, _kind, [_oldPrefsKey], () {
    final old = prefs.getStringList(_oldPrefsKey) ?? const [];
    return [
      for (final (i, entry) in old.indexed)
        RecordOp.put(_kind, '0/${'$i'.padLeft(6, '0')}', entry),
    ];
  });
  return DeviceRecords.instance.list(_kind);
}

/// A reply typed into a notification that could not be sent: the text waits as
/// a draft of that chat, and a notification with it says it was not sent. It
/// may come from a background isolate, so it goes through the device records.
Future<void> keepUnsentReply(NotificationTarget target, String text) async {
  try {
    final account = target.account;
    if (account != null) {
      await DeviceRecords.instance.apply([
        RecordOp.put(
          _kind,
          '${DateTime.now().microsecondsSinceEpoch}',
          jsonEncode([account, target.roomId, text]),
        ),
      ]);
    }
  } catch (e) {
    debugPrint('Unsent reply not stored: ${e.runtimeType}');
  }
  try {
    final l10n = await loadNotificationL10n();
    await FlutterLocalNotificationsPlugin().show(
      id: target.roomId.hashCode,
      title: l10n.notificationReplyNotSent,
      body: text,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'messages',
          l10n.messages,
          importance: Importance.high,
          priority: Priority.high,
        ),
        iOS: const DarwinNotificationDetails(),
      ),
      payload: target.payload,
    );
  } catch (e) {
    debugPrint('Unsent reply not shown: ${e.runtimeType}');
  }
}

/// Moves what [keepUnsentReply] stored into the drafts, after anything already
/// typed there; true when there was something. A chat asks as it opens.
Future<bool> takeUnsentReplies() async {
  try {
    final kept = await _kept();
    if (kept.isEmpty) return false;
    await DeviceRecords.instance.apply([
      for (final id in kept.keys) RecordOp.delete(_kind, id),
    ]);
    for (final entry in kept.values) {
      final [account, room, text] = (jsonDecode(entry) as List).cast<String>();
      AccountDrafts.add(account, room, text);
    }
    return true;
  } catch (e) {
    debugPrint('Unsent replies not read: ${e.runtimeType}');
    return false;
  }
}

/// A signed-out account leaves no reply behind.
Future<void> forgetUnsentReplies(String userId) async {
  try {
    final kept = await _kept();
    await DeviceRecords.instance.apply([
      for (final entry in kept.entries)
        if ((jsonDecode(entry.value) as List).first == userId)
          RecordOp.delete(_kind, entry.key),
    ]);
  } catch (e) {
    debugPrint('Unsent replies not removed: ${e.runtimeType}');
  }
}
