// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';

final RegExp _forbidden = RegExp(r'[/\\:*?"<>|\u0000-\u001F\u007F]');
final RegExp _reserved = RegExp(
  r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$',
  caseSensitive: false,
);

const int _maxNameBytes = 255;

/// Turns [name] into a string that is a legal file name on Android, Linux and
/// Windows while keeping every non-Latin letter: only `/ \ : * ? " < > |` and
/// control characters become `_`. Leading/trailing spaces and trailing dots are
/// stripped, `.`/`..`/empty give [fallback], Windows reserved device names get
/// a `_` prefix, and the result is at most 255 UTF-8 bytes (the extension is
/// kept, no code point is cut).
String safeFileName(String name, {String fallback = 'file'}) {
  var s = name.replaceAll(_forbidden, '_');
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
