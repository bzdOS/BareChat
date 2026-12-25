// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'package:barechat/barechat/app/account_drafts.dart';
import 'package:barechat/barechat/app/account_records.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/app/notification_target.dart';
import 'package:barechat/barechat/domain/notification_strings.dart';

const _kind = AccountRecords.unsentKind;

/// The stored replies that are in a draft now, by account and room, and every
/// one put into a draft by this process.
final _inDraft = <(String, String), Set<String>>{};
final _taken = <String>{};

/// A reply typed into a notification that could not be sent: the text waits as
/// a draft of that chat, and a notification with it says it was not sent. It
/// may come from a background isolate, so it goes into the records of its
/// account; when those cannot be written it is only shown, never stored as
/// plain text.
Future<void> keepUnsentReply(NotificationTarget target, String text) async {
  try {
    final account = target.account;
    if (account != null) {
      final records = await AccountRecords.of(account);
      await records?.apply([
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
      body: await notificationsLocked() ? null : text,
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

List<String> _parts(String stored) =>
    (jsonDecode(stored) as List).cast<String>();

/// Puts what [keepUnsentReply] stored into the drafts, after anything already
/// typed there; true when there was something new. A chat asks as it opens,
/// naming the account [open]. The record stays until the draft is sent or
/// erased ([dropTakenReplies]): drafts live only in memory.
Future<bool> takeUnsentReplies([String? open]) async {
  var any = false;
  void offer(Map<String, String> rows) {
    for (final entry in rows.entries) {
      final [of, room, text] = _parts(entry.value);
      if (!_taken.add(entry.key)) continue;
      AccountDrafts.add(of, room, text);
      (_inDraft[(of, room)] ??= {}).add(entry.key);
      any = true;
    }
  }

  for (final path in (await AccountRecords.stores(open)).keys) {
    try {
      offer(await AccountRecords.at(path).list(_kind));
    } catch (e) {
      debugPrint('Unsent replies not read: ${e.runtimeType}');
    }
  }
  return any;
}

/// The draft of [roomId] under [account] was sent or erased: the replies that
/// were in it are done with.
Future<void> dropTakenReplies(String? account, String roomId) async {
  if (account == null) return;
  final ids = _inDraft.remove((account, roomId));
  if (ids == null) return;
  final deletes = [for (final id in ids) RecordOp.delete(_kind, id)];
  try {
    final records = await AccountRecords.of(account);
    await records?.apply(deletes);
  } catch (e) {
    (_inDraft[(account, roomId)] ??= {}).addAll(ids);
    debugPrint('Unsent reply not removed: ${e.runtimeType}');
  }
}

/// The draft was not put on screen: its replies are offered again.
void releaseTakenReplies(String? account, String roomId) {
  final ids = _inDraft.remove((account ?? '', roomId));
  if (ids != null) _taken.removeAll(ids);
}

/// A new process, for tests.
@visibleForTesting
void forgetTakenReplies() {
  _inDraft.clear();
  _taken.clear();
}

/// The account left this device: its replies go with the records of its store
/// (AccountRecords.erase).
void forgetUnsentReplies(String userId) {
  _inDraft.removeWhere((key, _) => key.$1 == userId);
}
