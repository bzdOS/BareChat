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
final RegExp _direction = RegExp(
  r'[\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]',
);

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

/// The extension of [name], lower case; null when it has none.
String? _extensionOf(String name) {
  final dot = name.lastIndexOf('.');
  return dot < 0 || dot == name.length - 1
      ? null
      : name.substring(dot + 1).toLowerCase();
}

/// Whether opening a file called [name] can only show or play it: its extension
/// is one of the types above. Without one the system would go by the contents.
bool isOpenableName(String name) => _openable.contains(_extensionOf(name));

const Map<String, String> _mediaKinds = {
  'm.image': 'image',
  'm.video': 'video',
  'm.audio': 'audio',
};

/// What media that says nothing of its type is opened as.
const Map<String, String> _kindDefaults = {
  'image': 'jpg',
  'video': 'mp4',
  'audio': 'ogg',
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
  'audio/m4a': 'm4a',
  'audio/x-m4a': 'm4a',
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
  final extension = _mediaExtension(type);
  return extension == null ? kind : '$kind.$extension';
}

String? _mediaExtension(String? mimeType) =>
    _mediaExtensions[mimeType?.split(';').first.trim().toLowerCase()];

/// The extension the working copy of a video or sound message carries for the
/// player, which may go by the name alone: from its type, and where it states
/// none from its kind. Null for a type not listed, and for other messages.
/// Nothing of the sender's file name goes into it.
String? playerExtension(Map<String, dynamic>? content) {
  final kind = _mediaKinds[content?['msgtype']];
  if (kind != 'video' && kind != 'audio') return null;
  final info = content?['info'];
  final type = info is Map ? info['mimetype']?.toString().trim() : null;
  if (type != null && type.isNotEmpty) {
    final extension = _mediaExtension(type);
    final played =
        _kindExtensions['video']!.contains(extension) ||
        _kindExtensions['audio']!.contains(extension);
    return played ? extension : null;
  }
  if (kind == 'video') return 'mp4';
  return content?['org.matrix.msc3245.voice'] != null ? 'ogg' : 'mp3';
}

/// The name under which a message's media is opened: the one it was sent with,
/// made safe, with the extension of its type when it has none, or of its kind
/// ([msgtype]) when the sender gave no type either. Null when that is not a
/// name the system only shows or plays.
String? openingName(String sent, String? mimeType, {String? msgtype}) {
  var name = safeFileName(sent);
  if (_extensionOf(name) == null) {
    final extension =
        _mediaExtension(mimeType) ?? _kindDefaults[_mediaKinds[msgtype]];
    if (extension == null) return null;
    name = safeFileName('$name.$extension');
  }
  return isOpenableName(name) ? name : null;
}

/// The name under which media of [kind] (`image`, `video`, `audio`) is saved
/// without the user being asked: [name] when it ends as a file of that kind
/// does, else [name] with the extension of its type in place of its own. Null
/// when neither says it is one.
String? unaskedMediaName(String name, String kind, String? mimeType) {
  final extensions = _kindExtensions[kind]!;
  if (extensions.contains(_extensionOf(name))) return name;
  final extension = _mediaExtension(mimeType);
  if (extension == null || !extensions.contains(extension)) return null;
  final stem = name.replaceFirst(
    RegExp(r'\.(?![0-9]+$)[A-Za-z0-9_-]{1,16}$'),
    '',
  );
  return safeFileName('$stem.$extension');
}
