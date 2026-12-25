// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_OUTGOING_PREVIEW
/// purpose: The picture of an own media send (the image itself, a video's
///   poster) from the moment it is sent until the real media is on screen:
///   the bytes held in memory while nothing else has them, a file the core
///   wrote from its send queue once it does. Without it the bubble blinks or
///   says the image is unavailable.
/// input: [hold] at send time; [keepFile] when a queued send's file resolved.
/// output: [of] — the provider for a bubble, by its id or its transaction.
// END_OUTGOING_PREVIEW
import 'dart:io';
import 'dart:typed_data';

import 'package:barechat/barechat/domain/models.dart';
import 'package:flutter/painting.dart';

class OutgoingPreview {
  OutgoingPreview._();

  /// Upper bound of the bytes kept; the newest picture is always kept.
  static const int memoryCap = 48 * 1024 * 1024;

  /// Widest a held picture is decoded, in pixels.
  static const int decodeWidth = 1280;

  static final Map<String, Uint8List> _bytes = {};
  static final Map<String, String> _files = {};

  static void hold(String id, Uint8List picture) {
    _bytes[id] = picture;
    var total = _bytes.values.fold<int>(0, (n, b) => n + b.length);
    while (total > memoryCap && _bytes.length > 1) {
      total -= _bytes.remove(_bytes.keys.first)!.length;
    }
  }

  /// The same send under a second id (the queue's, the server's).
  static void alias(String from, String to) {
    final held = _bytes.remove(from);
    if (held != null) _bytes[to] = held;
    final file = _files[from];
    if (file != null) _files[to] = file;
  }

  /// [path] holds the picture of [id]: the bytes in memory are not needed.
  static void keepFile(BCEvent event, String path) {
    _files[event.id] = path;
    release(event);
  }

  /// Drops the bytes in memory: the picture is on screen from elsewhere.
  static void release(BCEvent event) {
    for (final id in _ids(event)) {
      _bytes.remove(id);
    }
  }

  static int get heldBytes =>
      _bytes.values.fold<int>(0, (n, b) => n + b.length);

  /// Nothing of a session stays: not the bytes, not their decoded pictures.
  static void clear() {
    for (final held in _bytes.values) {
      _bounded(MemoryImage(held)).evict();
    }
    for (final path in _files.values) {
      file(path).evict();
    }
    _bytes.clear();
    _files.clear();
  }

  static ImageProvider? of(BCEvent event) {
    for (final id in _ids(event)) {
      final held = _bytes[id];
      if (held != null) return _bounded(MemoryImage(held));
    }
    for (final id in _ids(event)) {
      final path = _files[id];
      if (path != null && File(path).existsSync()) return file(path);
    }
    return null;
  }

  static ImageProvider file(String path) => _bounded(FileImage(File(path)));

  static ImageProvider _bounded(ImageProvider source) => ResizeImage(
    source,
    width: decodeWidth,
    policy: ResizeImagePolicy.fit,
  );

  static List<String> _ids(BCEvent event) => [
    event.id,
    if (event.transactionId != null) 'queued-${event.transactionId}',
  ];
}
