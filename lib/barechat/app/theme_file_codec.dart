// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_THEME_FILE_CODEC
/// purpose: REQ-THEME-025 (issues #1572, #2589): "User can customize app appearance
/// via theme file configuration" — a JSON snapshot of the customizable
/// theme settings (mode, OLED, compact spacing, reduced animations, font
/// size, accent color, chat background) that can be exported to a file and
/// later re-imported, either as a backup/sync mechanism between devices or
/// to share a hand-tuned look with someone else.
///
/// Deliberately a plain, dependency-free codec (no Flutter/BuildContext
/// imports) so it's fully unit-testable without a widget tree, and so the
/// UI layer (lib/barechat/ui/theme_settings.dart) that reads/writes actual
/// files stays a thin wrapper around this — the part with real file I/O and
/// platform file-picker calls is exactly the part that's hardest to test,
/// so keeping it thin minimizes what depends on that.
// END_THEME_FILE_CODEC
library;

import 'dart:convert';

/// Recognized theme-mode strings — same three values
/// `ThemeMode.values.map((m) => m.name)` produces, kept as a literal set
/// here rather than importing `package:flutter/material.dart` just for the
/// enum.
const kThemeFileModes = {'light', 'dark', 'system'};

class ThemeFileFormatException implements Exception {
  final String message;
  const ThemeFileFormatException(this.message);
  @override
  String toString() => 'ThemeFileFormatException: $message';
}

class BCThemeFileData {
  /// Bumped only if a future change makes old files unreadable; readers
  /// should not reject a *higher* version outright (forward-compatible
  /// fields would just be ignored by [fromMap]), only a structurally
  /// invalid one.
  static const currentVersion = 1;

  final String mode; // one of kThemeFileModes
  final bool oled;
  final bool compact;
  final bool reduceAnimations;
  final double fontSize;

  /// Accent color as an ARGB int, or null for "use the default accent".
  final int? accent;

  /// Chat background as an ARGB int, or 0 for "use the default background"
  /// — matches theme_settings.dart's own `_chatBackground` convention
  /// (0 = default, see `_chatBackgroundDefaultSwatch`).
  final int chatBackground;

  const BCThemeFileData({
    required this.mode,
    required this.oled,
    required this.compact,
    required this.reduceAnimations,
    required this.fontSize,
    required this.accent,
    required this.chatBackground,
  });

  Map<String, Object?> toMap() => {
    'version': currentVersion,
    'mode': mode,
    'oled': oled,
    'compact': compact,
    'reduceAnimations': reduceAnimations,
    'fontSize': fontSize,
    'accent': accent,
    'chatBackground': chatBackground,
  };

  String encode() => const JsonEncoder.withIndent('  ').convert(toMap());

  /// Parses a decoded JSON map. Throws [ThemeFileFormatException] — never
  /// a raw TypeError/FormatException — on anything structurally wrong, so
  /// callers can show one consistent "not a valid BareChat theme file"
  /// message regardless of what specifically was wrong with it.
  factory BCThemeFileData.fromMap(Map<String, Object?> map) {
    final mode = map['mode'];
    if (mode is! String || !kThemeFileModes.contains(mode)) {
      throw ThemeFileFormatException(
        '"mode" must be one of ${kThemeFileModes.join('/')}, got: $mode',
      );
    }
    final oled = map['oled'];
    if (oled is! bool) {
      throw const ThemeFileFormatException('"oled" must be a boolean');
    }
    final compact = map['compact'];
    if (compact is! bool) {
      throw const ThemeFileFormatException('"compact" must be a boolean');
    }
    final reduceAnimations = map['reduceAnimations'];
    if (reduceAnimations is! bool) {
      throw const ThemeFileFormatException(
        '"reduceAnimations" must be a boolean',
      );
    }
    final fontSizeRaw = map['fontSize'];
    if (fontSizeRaw is! num) {
      throw const ThemeFileFormatException('"fontSize" must be a number');
    }
    // Matches the Slider's own range in theme_settings.dart's font-size
    // control (min: 11, max: 22) — clamp rather than reject, so a file
    // saved by a future version with a wider range still loads sensibly
    // instead of round-tripping an error.
    final fontSize = fontSizeRaw.toDouble().clamp(11.0, 22.0);
    final accentRaw = map['accent'];
    if (accentRaw != null && accentRaw is! int) {
      throw const ThemeFileFormatException(
        '"accent" must be an integer or null',
      );
    }
    final chatBackgroundRaw = map['chatBackground'];
    if (chatBackgroundRaw is! int) {
      throw const ThemeFileFormatException(
        '"chatBackground" must be an integer',
      );
    }
    return BCThemeFileData(
      mode: mode,
      oled: oled,
      compact: compact,
      reduceAnimations: reduceAnimations,
      fontSize: fontSize,
      accent: accentRaw as int?,
      chatBackground: chatBackgroundRaw,
    );
  }

  /// Parses a raw JSON string (the contents of an exported `.json` file).
  /// Throws [ThemeFileFormatException] for anything that isn't valid JSON
  /// or isn't a JSON object at the top level, in addition to the field
  /// validation [fromMap] does.
  factory BCThemeFileData.decode(String source) {
    Object? decoded;
    try {
      decoded = jsonDecode(source);
    } on FormatException catch (e) {
      throw ThemeFileFormatException('not valid JSON: ${e.message}');
    }
    if (decoded is! Map) {
      throw const ThemeFileFormatException('theme file must be a JSON object');
    }
    return BCThemeFileData.fromMap(decoded.cast<String, Object?>());
  }
}
