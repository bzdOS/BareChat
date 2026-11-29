// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:shared_preferences/shared_preferences.dart';

/// Messages the user hid on this device only ("Delete for me"). The ids are
/// kept per room in app preferences under `hidden_events:<roomId>`; nothing
/// is sent to the server and other participants still see the messages.
class HiddenMessages {
  HiddenMessages._();

  static const String keyPrefix = 'hidden_events:';

  /// In-memory mirror so synchronous readers (the chat list preview) can
  /// check an id without touching storage.
  static final Map<String, Set<String>> _cache = {};

  static String keyFor(String roomId) => '$keyPrefix$roomId';

  static bool isHidden(String roomId, String? eventId) =>
      eventId != null && (_cache[roomId]?.contains(eventId) ?? false);

  static Set<String> idsOf(String roomId) => _cache[roomId] ?? const {};

  /// Loads the stored ids of one room into the mirror and returns them.
  static Future<Set<String>> load(
    Future<SharedPreferences> Function() prefs,
    String roomId,
  ) async {
    final p = await prefs();
    final ids = p.getStringList(keyFor(roomId)) ?? const <String>[];
    return _cache.putIfAbsent(roomId, () => {})..addAll(ids);
  }

  /// Loads every room's stored ids (used once by the chat list).
  static Future<void> loadAll(
    Future<SharedPreferences> Function() prefs,
  ) async {
    final p = await prefs();
    for (final k in p.getKeys()) {
      if (!k.startsWith(keyPrefix)) continue;
      final room = k.substring(keyPrefix.length);
      _cache
          .putIfAbsent(room, () => {})
          .addAll(p.getStringList(k) ?? const <String>[]);
    }
  }

  static Future<void> add(
    Future<SharedPreferences> Function() prefs,
    String roomId,
    String eventId,
  ) async {
    final set = _cache.putIfAbsent(roomId, () => {});
    set.add(eventId);
    final p = await prefs();
    await p.setStringList(keyFor(roomId), set.toList());
  }

  /// Forgets the in-memory mirror (tests simulate a restart with this).
  static void resetMemory() => _cache.clear();
}
