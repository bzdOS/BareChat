// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

/// A file the person pressed Send on that the core has not been given yet
/// (still being prepared, or waiting behind the file before it).
class OutgoingFile {
  OutgoingFile(
    this.roomId,
    this.name,
    this.mime,
    this.bytes, {
    this.caption = '',
  });

  final String roomId;
  final String name;
  final String mime;
  final String caption;

  /// The bytes as they would be sent (metadata already removed if asked).
  final Future<List<int>> Function() bytes;
}

/// The files between the person's Send and the core. Whoever closes the core
/// waits for this to empty and keeps what is left, so none of them vanishes.
class OutgoingFiles {
  static final List<OutgoingFile> _waiting = [];
  static final List<(String, String)> _kept = [];

  static bool get isEmpty => _waiting.isEmpty;

  static Completer<void>? _emptied;

  /// Completes once no file is waiting to be handed to the core.
  static Future<void> drained() async {
    while (_waiting.isNotEmpty) {
      await (_emptied ??= Completer<void>()).future;
    }
  }

  static void _wake() {
    if (_waiting.isNotEmpty) return;
    _emptied?.complete();
    _emptied = null;
  }

  /// Sends the core has been given and has not answered yet.
  static int sending = 0;

  static void sent() {
    if (sending > 0) sending--;
  }

  /// Files that signing out now would discard.
  static int get unsent => _waiting.length + sending;

  static bool has(String roomId, String name) =>
      _waiting.any((f) => f.roomId == roomId && f.name == name);

  static OutgoingFile expect(OutgoingFile file) {
    _waiting.add(file);
    return file;
  }

  static int count(String roomId, String name) =>
      _waiting.where((f) => f.roomId == roomId && f.name == name).length;

  /// Takes this very file off the list, if it is still there.
  static void drop(OutgoingFile file) {
    _waiting.remove(file);
    _wake();
  }

  /// The send is about to reach the core; false when the file was kept unsent
  /// instead and must not go too.
  static bool hand(String roomId, String name) {
    if (_kept.remove((roomId, name))) return false;
    done(roomId, name);
    return true;
  }

  /// Nothing more will happen with the file.
  static void done(String roomId, String name) {
    final at = _waiting.indexWhere((f) => f.roomId == roomId && f.name == name);
    if (at >= 0) _waiting.removeAt(at);
    _wake();
  }

  static List<OutgoingFile> takeAll() {
    final left = List<OutgoingFile>.of(_waiting);
    _waiting.clear();
    _kept.addAll(left.map((f) => (f.roomId, f.name)));
    _wake();
    return left;
  }

  static void clear() {
    _waiting.clear();
    _kept.clear();
    sending = 0;
    _wake();
  }
}
