// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_LOCALE_FALLBACKS
/// purpose: What stands in for a language BareChat ships that the libraries
///   below it do not know: intl (dates, numbers) and Flutter's Material,
///   Cupertino and Widgets strings. Without it such a language throws on the
///   first message time.
/// intent: the only place that names a stand-in. Code formatting a date takes
///   its intl locale from [dateLocaleName]; a MaterialApp takes its delegates
///   from [appLocalizationsDelegates]. scripts/check_l10n_coverage.py refuses
///   anything else under lib/.
/// END_LOCALE_FALLBACKS
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;
import 'package:intl/number_symbols_data.dart';

/// By `Locale.toString()`: the nearest convention a reader of that language is
/// used to. Day-month order and a 24h clock for Esperanto, Interlingua,
/// Interlingue and Tibetan; French for Kabyle, read beside it in Algeria;
/// Cantonese and Traditional Chinese as Hong Kong and Taiwan write them.
const _standIns = <String, String>{
  'bo': 'en_GB',
  'eo': 'en_GB',
  'ia': 'en_GB',
  'ie': 'en_GB',
  'kab': 'fr',
  'yue': 'zh_HK',
  'zh_Hant': 'zh_TW',
};

// START_DATE_LOCALE_NAME
/// purpose: The locale name to hand to an intl `DateFormat` for [locale].
/// input: locale: Locale — the app's current locale.
/// output: String — the language itself if intl has its date data, else its
///   stand-in; never a name `DateFormat` throws on.
String dateLocaleName(Locale locale) {
  final name = locale.toString();
  if (intl.DateFormat.localeExists(name)) return name;
  return _standIns[name] ??
      intl.Intl.verifiedLocale(
        name,
        intl.DateFormat.localeExists,
        onFailure: (_) => 'en_US',
      )!;
}
// END_DATE_LOCALE_NAME

// START_APP_DELEGATES
/// purpose: The delegates every MaterialApp of the app is given: the generated
///   ones, then a stand-in for each Flutter set that lacks the language.
/// intent: the generated strings format numbers with the language's own name,
///   where no function of ours can be called, so intl is given those names
///   here, before the first string is built.
final List<LocalizationsDelegate<dynamic>> appLocalizationsDelegates = () {
  for (final locale in L10n.supportedLocales) {
    final name = locale.toString();
    final standIn = _standIns[name];
    if (standIn != null && !intl.NumberFormat.localeExists(name)) {
      numberFormatSymbols[name] = numberFormatSymbols[standIn]!;
    }
  }
  return <LocalizationsDelegate<dynamic>>[
    ...L10n.localizationsDelegates,
    // The first delegate of a type that supports the locale wins, so these
    // load only for what the generated list above cannot.
    const _StandInDelegate<MaterialLocalizations>(
      GlobalMaterialLocalizations.delegate,
    ),
    const _StandInDelegate<CupertinoLocalizations>(
      GlobalCupertinoLocalizations.delegate,
    ),
    const _StandInDelegate<WidgetsLocalizations>(
      GlobalWidgetsLocalizations.delegate,
    ),
  ];
}();
// END_APP_DELEGATES

class _StandInDelegate<T> extends LocalizationsDelegate<T> {
  const _StandInDelegate(this.flutters);

  final LocalizationsDelegate<T> flutters;

  @override
  bool isSupported(Locale locale) => !flutters.isSupported(locale);

  @override
  Future<T> load(Locale locale) {
    final parts = (_standIns[locale.toString()] ?? 'en').split('_');
    return flutters.load(Locale(parts.first, parts.elementAtOrNull(1)));
  }

  @override
  bool shouldReload(_StandInDelegate<T> old) => false;
}
