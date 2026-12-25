// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';

final RegExp _forbidden = RegExp(r'[/\\:*?"<>|\u0000-\u001F\u007F]');
final RegExp _reserved = RegExp(
  r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$',
  caseSensitive: false,
);

/// Marks that change the direction text is shown in: with one of them a name
/// ending in `exe` reads as a picture's.
final RegExp _direction = RegExp(r'[\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]');

const int _maxNameBytes = 255;

/// Turns [name] into a string that is a legal file name on Android, Linux and
/// Windows while keeping every non-Latin letter: only `/ \ : * ? " < > |` and
/// control characters become `_`, direction marks are dropped. Leading/trailing spaces and trailing dots are
/// stripped, `.`/`..`/empty give [fallback], Windows reserved device names get
/// a `_` prefix, and the result is at most 255 UTF-8 bytes (the extension is
/// kept, no code point is cut).
String safeFileName(String name, {String fallback = 'file'}) {
  var s = name.replaceAll(_direction, '').replaceAll(_forbidden, '_');
  s = s.replaceAll(RegExp(r'^ +'), '').replaceAll(RegExp(r'[ .]+$'), '');
  if (s.isEmpty || s == '.' || s == '..') return fallback;
  if (_reserved.hasMatch(s)) s = '_$s';
  return _capBytes(s);
}

int _bytes(String s) => utf8.encode(s).length;

String _capBytes(String s) {
  if (_bytes(s) <= _maxNameBytes) return s;
  final dot = s.lastIndexOf('.');
  var ext = dot > 0 ? s.substring(dot) : '';
  if (_bytes(ext) > 32) ext = '';
  final stem = ext.isEmpty ? s : s.substring(0, s.length - ext.length);
  final budget = _maxNameBytes - _bytes(ext);
  var out = '';
  var used = 0;
  for (final r in stem.runes) {
    final ch = String.fromCharCode(r);
    final n = _bytes(ch);
    if (used + n > budget) break;
    out += ch;
    used += n;
  }
  out = out.replaceAll(RegExp(r'[ .]+$'), '');
  return '$out$ext';
}

/// Types the system shows or plays rather than runs.
const Set<String> _openable = {
  'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'heic', 'avif', 'tif', 'tiff',
  'ico', 'mp3', 'm4a', 'aac', 'ogg', 'oga', 'opus', 'wav', 'flac', //
  'mp4', 'm4v', 'mov', 'webm', 'mkv', 'avi',
  'pdf', 'txt', 'md', 'csv', 'log', 'rtf', 'epub',
  'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'odt', 'ods', 'odp',
  'zip', '7z', 'rar', 'tar', 'gz',
};

/// Whether opening a file called [name] can only show or play it: it has no
/// extension, or one of the types above.
bool isOpenableName(String name) {
  final dot = name.lastIndexOf('.');
  return dot < 0 || _openable.contains(name.substring(dot + 1).toLowerCase());
}

const Map<String, String> _mediaKinds = {
  'm.image': 'image',
  'm.video': 'video',
  'm.audio': 'audio',
};

/// The extensions a body of each kind may end in to be a file's name.
const Map<String, Set<String>> _kindExtensions = {
  'image': {
    'jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'avif', 'bmp', 'tif', //
    'tiff',
  },
  'video': {'mp4', 'm4v', 'mov', 'webm', 'mkv', 'avi'},
  'audio': {
    'mp3', 'm4a', 'aac', 'ogg', 'oga', 'opus', 'wav', 'flac', 'webm', //
  },
};

const Map<String, String> _mediaExtensions = {
  'image/jpeg': 'jpg',
  'image/png': 'png',
  'image/gif': 'gif',
  'image/webp': 'webp',
  'image/heic': 'heic',
  'image/avif': 'avif',
  'image/bmp': 'bmp',
  'image/tiff': 'tiff',
  'video/mp4': 'mp4',
  'video/quicktime': 'mov',
  'video/webm': 'webm',
  'video/x-matroska': 'mkv',
  'audio/mpeg': 'mp3',
  'audio/mp4': 'm4a',
  'audio/ogg': 'ogg',
  'audio/opus': 'opus',
  'audio/wav': 'wav',
  'audio/x-wav': 'wav',
  'audio/flac': 'flac',
  'audio/aac': 'aac',
  'audio/webm': 'webm',
};

/// The name a message's media goes by: its `filename`; without one the body.
/// For a picture, video or sound a body is that name only when it ends as such
/// a file does (the way clients without the field send it); anything else is a
/// caption, and the media is named after its kind and type. [msgtype] serves
/// where [content] has none.
String? sentFileName(
  Map<String, dynamic>? content,
  String? body, {
  String? msgtype,
}) {
  final given = content?['filename']?.toString();
  if (given != null && given.isNotEmpty) return given;
  final kind = _mediaKinds[content?['msgtype'] ?? msgtype];
  if (kind == null) return body;
  final dot = body?.lastIndexOf('.') ?? -1;
  if (dot > 0 &&
      _kindExtensions[kind]!.contains(body!.substring(dot + 1).toLowerCase())) {
    return body;
  }
  final info = content?['info'];
  final type = info is Map ? info['mimetype']?.toString() : null;
  final extension =
      _mediaExtensions[type?.split(';').first.trim().toLowerCase()];
  return extension == null ? kind : '$kind.$extension';
}
