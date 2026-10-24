// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/features/locale_resolution.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const supported = [
    Locale('en'),
    Locale('de'),
    Locale('fr'),
    Locale('pt', 'BR'),
  ];

  // covers: REQ-PLAT-002
  test(
    'REQ-PLAT-002: null device locale list falls back to first supported',
    () {
      expect(resolveAppLocale(null, supported), const Locale('en'));
    },
  );

  // covers: REQ-PLAT-002
  test(
    'REQ-PLAT-002: empty device locale list falls back to first supported',
    () {
      expect(resolveAppLocale(const [], supported), const Locale('en'));
    },
  );

  // covers: REQ-PLAT-002
  test('REQ-PLAT-002: uncommon FI+EO+EN combination (FC #89/#792) resolves to '
      'English instead of crashing', () {
    // Finnish and Esperanto aren't in supportedLocales; English is third in
    // the device's list. The exact scenario reported to crash Flutter's own
    // default locale-list resolution on iOS.
    const deviceLocales = [Locale('fi'), Locale('eo'), Locale('en')];
    expect(resolveAppLocale(deviceLocales, supported), const Locale('en'));
  });

  test('exact language+country match wins over a language-only match', () {
    const deviceLocales = [Locale('pt', 'PT'), Locale('pt', 'BR')];
    // 'pt_PT' has no exact match in supportedLocales, but 'pt_BR' does —
    // since it comes second in the device list, the language-only match on
    // 'pt_PT' must not shadow the later exact match.
    expect(
      resolveAppLocale(deviceLocales, supported),
      const Locale('pt', 'BR'),
    );
  });

  test('language-only match is used when no exact match exists', () {
    const deviceLocales = [Locale('de', 'AT')];
    expect(resolveAppLocale(deviceLocales, supported), const Locale('de'));
  });

  test('a completely unsupported device locale list falls back safely', () {
    const deviceLocales = [Locale('xx'), Locale('yy', 'ZZ')];
    expect(resolveAppLocale(deviceLocales, supported), const Locale('en'));
  });

  test('an empty supportedLocales list still resolves without throwing', () {
    expect(
      resolveAppLocale(const [Locale('en')], const []),
      const Locale('en'),
    );
  });

  // covers: REQ-L10N-001
  group('REQ-L10N-001: localeFromStoredCode', () {
    const locales = [
      Locale('en'),
      Locale('ar'),
      Locale('pt'),
      Locale('pt', 'BR'),
      Locale('pt', 'PT'),
      Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    ];

    test('plain language code (no country/script) round-trips', () {
      expect(localeFromStoredCode('en', locales), const Locale('en'));
      expect(localeFromStoredCode('ar', locales), const Locale('ar'));
    });

    test('country-variant code parses to the right Locale, not a mangled '
        'single-arg languageCode', () {
      // Regression: `Locale('pt_BR')` (the old single-arg call site in
      // fluffy_chat_app.dart) builds a Locale whose languageCode is the
      // literal string "pt_BR" — it does not equal `Locale('pt', 'BR')` and
      // matches nothing in supportedLocales.
      final resolved = localeFromStoredCode('pt_BR', locales);
      expect(resolved, const Locale('pt', 'BR'));
      expect(resolved, isNot(const Locale('pt_BR')));
    });

    test('script-variant code (zh_Hant) parses correctly', () {
      expect(
        localeFromStoredCode('zh_Hant', locales),
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      );
    });

    test('unknown/dropped code falls back to null (system resolution), not '
        'a crash', () {
      expect(localeFromStoredCode('xx_YY', locales), isNull);
    });
  });
}
