// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'models.dart';

/// purpose: A short tag for every room whose visible name another room also
/// carries, so two rows titled the same can still be told apart in the chat
/// list. Rooms with a name nobody else shares get no entry.
///
/// The tag is the room's canonical alias without its server part
/// (`#hub-alpha`) when it has one that no same-named room shares. Otherwise it
/// comes from the room id's local part: a local part somebody chose (it has a
/// `-`, `_` or `.`, as in `!hub-fleet-infra:hubd`) is shown whole, because cut
/// short it reads as a broken word (`!hub-fleet-i`); a generated one (letters
/// only, `!AbCdEfGhIjKlMnOpQr:server`) is cut to the shortest prefix no
/// same-named room shares, never shorter than [minIdChars] characters so it
/// does not look like noise. Names are compared ignoring case and runs of
/// spaces, the way a reader compares them.
///
/// Computed over the rooms handed in, so the caller passes every room the app
/// knows, not only the ones a filter or a search currently shows: a tag must
/// not appear and vanish as the search text changes.
Map<String, String> roomDisambiguators(
  Iterable<BCRoom> rooms, {
  int minIdChars = 5,
}) {
  final byName = <String, List<BCRoom>>{};
  for (final room in rooms) {
    final key = _nameKey(room.displayName);
    if (key.isEmpty) continue;
    (byName[key] ??= <BCRoom>[]).add(room);
  }

  final tags = <String, String>{};
  for (final group in byName.values) {
    if (group.length < 2) continue;

    final aliasCount = <String, int>{};
    for (final room in group) {
      final alias = _aliasTag(room);
      if (alias != null) aliasCount[alias] = (aliasCount[alias] ?? 0) + 1;
    }

    final needId = <BCRoom>[];
    for (final room in group) {
      final alias = _aliasTag(room);
      if (alias != null && aliasCount[alias] == 1) {
        tags[room.id] = alias;
      } else {
        needId.add(room);
      }
    }
    if (needId.isEmpty) continue;

    final locals = <String, String>{};
    for (final room in needId) {
      final local = _idLocal(room.id);
      if (_isChosen(local)) {
        tags[room.id] = '!$local';
      } else {
        locals[room.id] = local;
      }
    }
    if (locals.isEmpty) continue;
    final longest = locals.values.fold<int>(0, (a, l) => l.length > a ? l.length : a);
    var length = minIdChars < longest ? minIdChars : longest;
    while (true) {
      final seen = <String, int>{};
      for (final local in locals.values) {
        final prefix = _prefix(local, length);
        seen[prefix] = (seen[prefix] ?? 0) + 1;
      }
      final unique = seen.values.every((n) => n == 1);
      if (unique || length >= longest) break;
      length++;
    }
    for (final entry in locals.entries) {
      tags[entry.key] = '!${_prefix(entry.value, length)}';
    }
  }
  return tags;
}

String _nameKey(String name) =>
    name.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

/// `#hub-alpha:server` -> `#hub-alpha`; null when the room has no alias.
String? _aliasTag(BCRoom room) {
  final alias = room.canonicalAlias?.trim() ?? '';
  if (alias.isEmpty) return null;
  final colon = alias.indexOf(':');
  final local = colon > 0 ? alias.substring(0, colon) : alias;
  return local.length > 1 ? local : null;
}

/// An id somebody wrote by hand has separators in it; a generated one is
/// letters (and digits) only. Whole, a chosen one is unique and readable.
bool _isChosen(String local) => local.contains(RegExp(r'[-_.]'));

/// `!abc123:server` -> `abc123`.
String _idLocal(String id) {
  final start = id.startsWith('!') ? 1 : 0;
  final colon = id.indexOf(':');
  return id.substring(start, colon > start ? colon : id.length);
}

String _prefix(String s, int length) =>
    s.length <= length ? s : s.substring(0, length);
