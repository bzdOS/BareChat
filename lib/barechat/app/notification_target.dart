// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// What a notification stands for, carried in its payload:
/// `<room>`, `<room>|<event>`, and with the account it was shown to
/// `<room>|<event>|<account>` (the event may be empty).
class NotificationTarget {
  const NotificationTarget(this.roomId, {this.eventId, this.account});

  final String roomId;
  final String? eventId;

  /// Null on a notification shown before the account was recorded.
  final String? account;

  String get payload {
    if (account != null) return '$roomId|${eventId ?? ''}|$account';
    return eventId == null ? roomId : '$roomId|$eventId';
  }

  static NotificationTarget? parse(String? payload) {
    final parts = (payload ?? '').split('|');
    if (parts.first.isEmpty) return null;
    String? part(int i) =>
        parts.length > i && parts[i].isNotEmpty ? parts[i] : null;
    return NotificationTarget(parts.first, eventId: part(1), account: part(2));
  }
}
