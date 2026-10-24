// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-025 (issues #1572, #2589): "User can customize app appearance
// via theme file configuration" — this is a plain-Dart unit test (no
// widgets, no Flutter bindings) for the JSON codec backing that: exporting
// the current theme to a file, and importing one back.
import 'package:barechat/barechat/app/theme_file_codec.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('round-trips every field exactly', () {
    const data = BCThemeFileData(
      mode: 'dark',
      oled: true,
      compact: true,
      reduceAnimations: false,
      fontSize: 16.5,
      accent: 0xFF1E88E5,
      chatBackground: 0xFF121212,
    );
    final decoded = BCThemeFileData.decode(data.encode());
    expect(decoded.mode, 'dark');
    expect(decoded.oled, isTrue);
    expect(decoded.compact, isTrue);
    expect(decoded.reduceAnimations, isFalse);
    expect(decoded.fontSize, 16.5);
    expect(decoded.accent, 0xFF1E88E5);
    expect(decoded.chatBackground, 0xFF121212);
  });

  test('round-trips a null accent (the "use default accent" case)', () {
    const data = BCThemeFileData(
      mode: 'system',
      oled: false,
      compact: false,
      reduceAnimations: false,
      fontSize: 14.5,
      accent: null,
      chatBackground: 0,
    );
    final decoded = BCThemeFileData.decode(data.encode());
    expect(decoded.accent, isNull);
    expect(decoded.chatBackground, 0);
    expect(decoded.mode, 'system');
  });

  test('rejects a non-JSON string with ThemeFileFormatException, not a raw '
      'FormatException', () {
    expect(
      () => BCThemeFileData.decode('not json at all {{{'),
      throwsA(isA<ThemeFileFormatException>()),
    );
  });

  test('rejects a JSON array (valid JSON, wrong shape)', () {
    expect(
      () => BCThemeFileData.decode('[1, 2, 3]'),
      throwsA(isA<ThemeFileFormatException>()),
    );
  });

  test('rejects an unknown "mode" value', () {
    expect(
      () => BCThemeFileData.decode(
        '{"mode": "rainbow", "oled": false, '
        '"compact": false, "reduceAnimations": false, "fontSize": 14, '
        '"accent": null, "chatBackground": 0}',
      ),
      throwsA(isA<ThemeFileFormatException>()),
    );
  });

  test('rejects a missing required field', () {
    expect(
      () => BCThemeFileData.decode('{"mode": "dark"}'),
      throwsA(isA<ThemeFileFormatException>()),
    );
  });

  test('rejects the wrong type for a boolean field', () {
    expect(
      () => BCThemeFileData.decode(
        '{"mode": "dark", "oled": "yes", '
        '"compact": false, "reduceAnimations": false, "fontSize": 14, '
        '"accent": null, "chatBackground": 0}',
      ),
      throwsA(isA<ThemeFileFormatException>()),
    );
  });

  test('clamps an out-of-range fontSize instead of throwing — future files '
      'with a wider range still load sensibly', () {
    final decoded = BCThemeFileData.decode(
      '{"mode": "dark", "oled": false, '
      '"compact": false, "reduceAnimations": false, "fontSize": 999, '
      '"accent": null, "chatBackground": 0}',
    );
    expect(decoded.fontSize, 22.0);

    final decodedLow = BCThemeFileData.decode(
      '{"mode": "dark", "oled": false, '
      '"compact": false, "reduceAnimations": false, "fontSize": -5, '
      '"accent": null, "chatBackground": 0}',
    );
    expect(decodedLow.fontSize, 11.0);
  });

  test('accepts an integer fontSize (not just a double)', () {
    final decoded = BCThemeFileData.decode(
      '{"mode": "light", "oled": false, '
      '"compact": false, "reduceAnimations": false, "fontSize": 14, '
      '"accent": null, "chatBackground": 0}',
    );
    expect(decoded.fontSize, 14.0);
  });

  test('encode() output is stable JSON containing the version field', () {
    const data = BCThemeFileData(
      mode: 'light',
      oled: false,
      compact: false,
      reduceAnimations: false,
      fontSize: 14.5,
      accent: null,
      chatBackground: 0,
    );
    final json = data.encode();
    expect(json.contains('"version": 1'), isTrue);
    expect(json.contains('"mode": "light"'), isTrue);
  });
}
