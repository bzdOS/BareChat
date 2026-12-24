// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Text typed and not sent, by the account it was typed under and the room: it
/// outlives the chat screen, which an account switch removes, and is never
/// offered to another account. Kept in memory, as the field itself was.
class AccountDrafts {
  static final Map<(String, String), String> _drafts = {};

  /// Accounts signed out of this device: a screen of theirs closing after that
  /// keeps nothing.
  static final Set<String> _left = {};

  static void put(String? userId, String roomId, String text) {
    if (userId == null || _left.contains(userId)) return;
    if (text.trim().isEmpty) {
      _drafts.remove((userId, roomId));
    } else {
      _drafts[(userId, roomId)] = text;
    }
  }

  /// A reply that was not sent, after whatever is already typed.
  static void add(String userId, String roomId, String text) {
    final typed = _drafts[(userId, roomId)];
    put(userId, roomId, typed == null ? text : '$typed\n$text');
  }

  /// The draft for a chat being opened; the account is signed in again if it
  /// was left.
  static String of(String? userId, String roomId) {
    _left.remove(userId);
    return _drafts[(userId ?? '', roomId)] ?? '';
  }

  /// The account left this device: what it had typed goes, and only its.
  static void forget(String userId) {
    _left.add(userId);
    _drafts.removeWhere((key, _) => key.$1 == userId);
  }

  static void clear() {
    _drafts.clear();
    _left.clear();
  }
}
