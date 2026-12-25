// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/agent/domain/shown_text.dart
// purpose: text of other people as a confirmation card shows it: no character
//   that is not seen but changes what the line reads as.
// invariant: what a card shows is what is sent; a text that is sent as it is
//   is stripped before both, arguments that cannot be changed are spelled out.
// END_AI_HEADER

/// Controls (but tab and line feed), marks and overrides of the writing
/// direction, and blanks of no width. Joiners stay: emoji and several scripts
/// are written with them.
final _unseen = RegExp(
  '[\u0000-\u0008\u000B-\u001F\u007F-\u009F\u061C\u200B\u200E\u200F'
  '\u2028-\u202E\u2060-\u2069\uFEFF]',
);

/// [text] without them.
String plainText(String text) => text.replaceAll(_unseen, '');

/// A name on one line: without them, runs of blanks as one.
String plainName(String name) =>
    plainText(name.replaceAll(RegExp(r'\s+'), ' ')).trim();

/// [text] with each of them written out as `\uXXXX`.
String spelledText(String text) => text.replaceAllMapped(
  _unseen,
  (m) => '\\u${m[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}',
);
