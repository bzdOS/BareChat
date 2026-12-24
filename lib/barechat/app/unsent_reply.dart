// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/app/account_drafts.dart';
import 'package:barechat/barechat/app/notification_target.dart';
import 'package:barechat/barechat/domain/notification_strings.dart';

const _key = 'unsent_replies';

/// A reply typed into a notification that could not be sent: the text waits as
/// a draft of that chat, and a notification with it says it was not sent. It
/// may come from a background isolate, so it goes through preferences.
Future<void> keepUnsentReply(NotificationTarget target, String text) async {
  try {
    final account = target.account;
    if (account != null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      await prefs.setStringList(_key, [
        ...?prefs.getStringList(_key),
        jsonEncode([account, target.roomId, text]),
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
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final kept = prefs.getStringList(_key);
    if (kept == null || kept.isEmpty) return false;
    await prefs.remove(_key);
    for (final entry in kept) {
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
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final kept = prefs.getStringList(_key);
    if (kept == null) return;
    await prefs.setStringList(_key, [
      for (final entry in kept)
        if ((jsonDecode(entry) as List).first != userId) entry,
    ]);
  } catch (e) {
    debugPrint('Unsent replies not removed: ${e.runtimeType}');
  }
}
