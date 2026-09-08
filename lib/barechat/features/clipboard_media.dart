// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Clipboard image paste for the chat composer.
// REQ-MEDIA-014 (mobile), REQ-MEDIA-015 (desktop), REQ-MEDIA-033
// (Ctrl+V/Cmd+V): reads an image straight off the system clipboard so a
// screenshot or a copied photo can be pasted into a message without saving
// it to disk first. Flutter's own `Clipboard` API (services.dart) only
// exchanges plain text, so this wraps `super_clipboard`, which exposes
// binary/image formats across mobile, desktop and web.
import 'dart:async';
import 'dart:typed_data';

import 'package:super_clipboard/super_clipboard.dart';

/// One image read off the system clipboard, ready to stage as a draft
/// attachment in the composer.
class ClipboardImage {
  final Uint8List bytes;
  final String mimeType;
  final String filename;
  const ClipboardImage(this.bytes, this.mimeType, this.filename);
}

/// Image formats accepted from the clipboard, in preference order, mapped to
/// the mimetype/extension the rest of the send pipeline
/// (ChatController.sendMedia) expects.
const Map<SimpleFileFormat, (String mime, String ext)> _kImageFormats = {
  Formats.png: ('image/png', 'png'),
  Formats.jpeg: ('image/jpeg', 'jpg'),
  Formats.webp: ('image/webp', 'webp'),
  Formats.gif: ('image/gif', 'gif'),
};

class ClipboardMedia {
  /// Reads the first image format the system clipboard can provide. Returns
  /// null when there is no image on the clipboard, the platform doesn't
  /// expose clipboard access at all (`SystemClipboard.instance == null`,
  /// e.g. some browsers outside a paste event), or reading it fails for any
  /// other reason (e.g. the platform reports clipboard access as available
  /// but the underlying read still errors) — callers should treat all of
  /// that as "nothing to paste" rather than a crash.
  static Future<ClipboardImage?> readImage() async {
    final clipboard = SystemClipboard.instance;
    if (clipboard == null) return null;
    try {
      final reader = await clipboard.read();
      for (final entry in _kImageFormats.entries) {
        if (!reader.canProvide(entry.key)) continue;
        final bytes = await _readFileBytes(reader, entry.key);
        if (bytes == null || bytes.isEmpty) continue;
        final (mime, ext) = entry.value;
        return ClipboardImage(bytes, mime, 'pasted.$ext');
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static Future<Uint8List?> _readFileBytes(ClipboardReader reader, SimpleFileFormat format) {
    final completer = Completer<Uint8List?>();
    final progress = reader.getFile(
      format,
      (file) async {
        try {
          completer.complete(await file.readAll());
        } catch (_) {
          completer.complete(null);
        }
      },
      onError: (_) => completer.complete(null),
    );
    // getFile() returns null (and never invokes the callback) when the
    // format turns out not to be available after all.
    if (progress == null) completer.complete(null);
    return completer.future;
  }
}
