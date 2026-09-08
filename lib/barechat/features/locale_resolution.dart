// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_LOCALE_RESOLUTION
/// purpose: Defensive device-locale resolution for app startup (REQ-PLAT-002).
/// intent: FC #89/#792 report Flutter's own default locale-list resolution
///   crashing on an uncommon device language-list combination (e.g. Finnish +
///   Esperanto + English on iOS). Startup must not depend on which languages
///   are configured on the device. Rather than let [MaterialApp] fall back to
///   its built-in `basicLocaleListResolution` (which does multi-level hash
///   lookups over the preferred-locale list), this app supplies its own
///   [Locale] resolution, wrapped so that inspecting an unusual/malformed
///   device locale list can never throw past app startup — any failure here
///   falls back to the first supported locale (English) instead of crashing.
/// END_LOCALE_RESOLUTION
import 'package:flutter/widgets.dart';

/// Resolves the app's [Locale] from the device's preferred-locale list
/// ([deviceLocales], e.g. `PlatformDispatcher.locales`) against the set of
/// locales BareChat ships translations for ([supportedLocales]).
///
/// Never throws: [supportedLocales] is expected to be non-empty (BareChat
/// always supports at least English), but even if that invariant somehow
/// doesn't hold, or anything about [deviceLocales] is unexpected, this
/// returns a locale rather than propagating an exception into app startup.
Locale resolveAppLocale(
  List<Locale>? deviceLocales,
  List<Locale> supportedLocales,
) {
  if (supportedLocales.isEmpty) {
    // L10n.supportedLocales is a static, non-empty const list in practice —
    // this is just the final line of defense so resolution truly never throws.
    return const Locale('en');
  }
  final fallback = supportedLocales.first;
  try {
    if (deviceLocales == null || deviceLocales.isEmpty) return fallback;
    // 1) Exact languageCode+countryCode match, in the device's preference order.
    for (final device in deviceLocales) {
      for (final supported in supportedLocales) {
        if (supported.languageCode == device.languageCode &&
            supported.countryCode == device.countryCode) {
          return supported;
        }
      }
    }
    // 2) languageCode-only match, in the device's preference order. This is
    // enough to resolve e.g. a Finnish+Esperanto+English list to English
    // even though BareChat has no dedicated Esperanto translation file
    // shipped as a *_supportedLocales entry mismatch, or similar edge cases.
    for (final device in deviceLocales) {
      for (final supported in supportedLocales) {
        if (supported.languageCode == device.languageCode) {
          return supported;
        }
      }
    }
    return fallback;
  } catch (_) {
    // Whatever went wrong inspecting the device's locale list, app startup
    // must not crash over it — fall back to a locale we definitely support.
    return fallback;
  }
}

/// Parses a locale code previously persisted by [AppState.setLocale] (see
/// `lib/barechat/app/app_state.dart`) back into the matching [Locale] from
/// [supportedLocales].
///
/// REQ-L10N-001: the in-app language picker used to only ever store one of
/// three literal values ('', 'en', 'ru'), so `Locale(appState.locale)` — a
/// *single-argument* `Locale` constructor call — was good enough: it treats
/// its one argument as a whole languageCode, which happens to be correct for
/// any code with no '_' in it. Once the picker offers all of
/// [L10n.supportedLocales] (58 locales, several of them country/script
/// variants persisted as e.g. 'pt_BR' or 'zh_Hant', matching
/// `Locale.toString()`'s own format), that single-arg constructor silently
/// breaks: `Locale('pt_BR')` builds a [Locale] whose languageCode is the
/// literal string "pt_BR", not `Locale('pt', 'BR')` — it matches nothing in
/// [supportedLocales] and MaterialApp.locale would render with no matching
/// localization delegate. This looks [code] up against the real
/// [supportedLocales] list by string equality instead of re-deriving subtags
/// by hand, so it is correct for every current and future entry in that list
/// without needing to guess which suffixes are country vs. script codes.
///
/// Returns null (meaning: fall back to system/device resolution) if [code]
/// matches none of [supportedLocales] — e.g. a locale that shipped in an
/// older app version and was later dropped.
Locale? localeFromStoredCode(String code, List<Locale> supportedLocales) {
  for (final locale in supportedLocales) {
    if (locale.toString() == code) return locale;
  }
  return null;
}
