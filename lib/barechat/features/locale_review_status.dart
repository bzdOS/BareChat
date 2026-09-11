// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_LOCALE_REVIEW_STATUS
/// purpose: Per-locale translation review status for the in-app language
///   picker (REQ-L10N-005).
/// intent: Every one of the 57 non-English locales under lib/l10n now
///   translates 100% of the template's keys (measured directly against
///   intl_en.arb, not just gen-l10n's own count) -- but that 100% was
///   produced by translation agents, not by a speaker of the language ever
///   reading it. A key-coverage percentage is therefore a metric an
///   already-100%-by-construction pass cannot move and cannot fail: it
///   would print "100%" for a minority/constructed-language translation
///   (Kabyle, Interlingue, Interlingua, Tibetan, ...) exactly as it would
///   for one that has actually had eyes on it. That is a metric with no
///   quality gate, in a nicer font.
///
///   What is still true and IS a real signal: whether a human who speaks
///   the language has ever read the translation. That is what this file
///   records, kept separate from the generated ARB files precisely because
///   it is not something a translation pass can compute about itself --
///   only a person recording a review can.
// END_LOCALE_REVIEW_STATUS
import 'package:flutter/widgets.dart';

/// How much human scrutiny a locale's translation has had.
///
/// Ordered worst-to-best; nothing here claims *quality*, only *how it was
/// produced and checked* -- a maintainer-reviewed translation can still have
/// mistakes, and an unreviewed one might read fine. The distinction this
/// project can actually stand behind is provenance, not a taste judgment
/// nobody has made yet.
enum LocaleReviewStatus {
  /// Machine/agent-translated and never read by a person who speaks the
  /// language. This is the honest DEFAULT for every locale not listed in
  /// [kLocaleReviewStatus] below, including every locale added in the
  /// future -- a new locale is unreviewed until someone records otherwise,
  /// never the other way around.
  unreviewed,

  /// A speaker of the language (not necessarily a project maintainer) has
  /// read through the translation and confirmed it makes sense.
  communityReviewed,

  /// A BareChat maintainer has reviewed the translation, or -- as with
  /// 'en' -- it is not a translation at all but the maintainer-authored
  /// template every other locale is translated from.
  maintainerReviewed,
}

/// Explicit overrides, keyed by the same [Locale.toString()] code used
/// throughout (`lib/barechat/features/locale_names.dart`,
/// `AppState.locale`): 'en', 'pt_BR', 'zh_Hant', etc.
///
/// Deliberately sparse. As of this writing NOT ONE of the 57 translated
/// locales has had a human reviewer -- they were produced by translation
/// agents this project ran, and "some are probably in better shape than
/// others" is a belief, not something this file will assert without
/// evidence. 'en' is the one entry that is not a claim about translation
/// quality: it is the maintainer-authored source text every other locale
/// is translated *from*, so it is [LocaleReviewStatus.maintainerReviewed]
/// by construction rather than by review.
///
/// To promote a locale once it genuinely has been read by a speaker, add
/// (or edit) its entry here -- do not touch the ARB files to do it, and do
/// not mark one reviewed on the strength of "the agent that translated it
/// said it looked fine" (that is exactly the unreviewed case this file
/// exists to distinguish from the real thing).
const Map<String, LocaleReviewStatus> kLocaleReviewStatus = {
  'en': LocaleReviewStatus.maintainerReviewed,
};

/// [locale]'s review status, defaulting to
/// [LocaleReviewStatus.unreviewed] for anything absent from
/// [kLocaleReviewStatus] -- including every currently-shipped translated
/// locale, and any locale added later that nobody has recorded a review
/// for yet. There is no unrecognized/unknown case: the fail-safe default
/// for a translation nobody has vouched for IS unreviewed.
LocaleReviewStatus localeReviewStatus(Locale locale) =>
    kLocaleReviewStatus[locale.toString()] ?? LocaleReviewStatus.unreviewed;
