// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_LOCALE_NAMES
/// purpose: Native-language display names for the in-app language picker
///   (REQ-L10N-001).
/// intent: user_settings.dart's "Language" dropdown used to hardcode only
///   three choices (System/English/Russian) even though the app ships
///   translations for 58 locales (lib/l10n/*.arb, L10n.supportedLocales).
///   Offering all 58 requires a label for each — showing a user their own
///   language's *native* name (so they can find it without already reading
///   English) rather than the raw BCP-47 code.
/// END_LOCALE_NAMES
import 'package:flutter/widgets.dart';

/// Native (endonym) display name for every locale in `L10n.supportedLocales`,
/// keyed by [Locale.toString()] (e.g. 'en', 'pt_BR', 'zh_Hant' — the same
/// string [AppState.setLocale] persists and
/// [localeFromStoredCode]/`locale_resolution.dart` parses back).
///
/// Kept as a plain data table rather than pulling in a new locale-name
/// package: Dart/`intl` has no built-in "native display name for locale X"
/// API, and these names are standard CLDR/ISO endonyms, not a design choice.
const Map<String, String> kLocaleNativeNames = {
  'en': 'English',
  'ar': 'العربية',
  'az': 'Azərbaycanca',
  'be': 'Беларуская',
  'bn': 'বাংলা',
  'bo': 'བོད་ཡིག',
  'ca': 'Català',
  'cs': 'Čeština',
  'da': 'Dansk',
  'de': 'Deutsch',
  'el': 'Ελληνικά',
  'eo': 'Esperanto',
  'es': 'Español',
  'et': 'Eesti',
  'eu': 'Euskara',
  'fa': 'فارسی',
  'fi': 'Suomi',
  'fil': 'Filipino',
  'fr': 'Français',
  'ga': 'Gaeilge',
  'gl': 'Galego',
  'he': 'עברית',
  'hi': 'हिन्दी',
  'hr': 'Hrvatski',
  'hu': 'Magyar',
  'ia': 'Interlingua',
  'id': 'Bahasa Indonesia',
  'ie': 'Interlingue',
  'it': 'Italiano',
  'ja': '日本語',
  'ka': 'ქართული',
  'kab': 'Taqbaylit',
  'ko': '한국어',
  'lt': 'Lietuvių',
  'lv': 'Latviešu',
  'nb': 'Norsk bokmål',
  'nl': 'Nederlands',
  'pl': 'Polski',
  'pt': 'Português',
  'pt_BR': 'Português (Brasil)',
  'pt_PT': 'Português (Portugal)',
  'ro': 'Română',
  'ru': 'Русский',
  'sk': 'Slovenčina',
  'sl': 'Slovenščina',
  'sq': 'Shqip',
  'sr': 'Српски',
  'sv': 'Svenska',
  'ta': 'தமிழ்',
  'te': 'తెలుగు',
  'th': 'ไทย',
  'tr': 'Türkçe',
  'uk': 'Українська',
  'uz': 'Oʻzbekcha',
  'vi': 'Tiếng Việt',
  'yue': '粵語',
  'zh': '中文',
  'zh_Hant': '中文（繁體）',
};

/// [locale]'s native display name, falling back to its raw
/// [Locale.toString()] code if it is somehow missing from
/// [kLocaleNativeNames] (should not happen for anything in
/// `L10n.supportedLocales`, but never crashes either way).
String localeNativeName(Locale locale) =>
    kLocaleNativeNames[locale.toString()] ?? locale.toString();
