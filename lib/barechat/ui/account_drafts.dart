// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Text typed and not sent, by the account it was typed under and the room: it
/// outlives the chat screen, which an account switch removes, and is never
/// offered to another account. Kept in memory, as the field itself was.
class AccountDrafts {
  static final Map<(String, String), String> _drafts = {};

  static void put(String? userId, String roomId, String text) {
    if (userId == null) return;
    if (text.trim().isEmpty) {
      _drafts.remove((userId, roomId));
    } else {
      _drafts[(userId, roomId)] = text;
    }
  }

  static String of(String? userId, String roomId) =>
      _drafts[(userId ?? '', roomId)] ?? '';

  static void clear() => _drafts.clear();
}
