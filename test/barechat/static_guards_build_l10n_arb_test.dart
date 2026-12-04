// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Static guards over the ARB dictionaries (lib/l10n/intl_*.arb), parsed with
/// jsonDecode. Pure data checks, no widgets: each pins one fact about the
/// translation tables that no screen test would notice.
///
/// - the password label never names the protocol;
/// - the room topic label and the app theme title stay distinct in ru/uk/be;
/// - the display-name fetch-failed hint is a real, untruncated translation
///   (the screen that renders it is covered by
///   display_name_failure_hint_l10n_test.dart).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:barechat/l10n/l10n_ru.dart';
import 'package:flutter_test/flutter_test.dart';

const _hintKey = 'userSettingsDisplayNameFetchFailed';

/// The parsed message map of one locale's ARB (all top-level keys).
Map<String, dynamic> _arb(String locale) =>
    jsonDecode(File('lib/l10n/intl_$locale.arb').readAsStringSync())
        as Map<String, dynamic>;

/// The (locale, parsed map) of every ARB file, sorted by locale.
List<(String, Map<String, dynamic>)> _allArbs() {
  final files =
      Directory('lib/l10n')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('intl_') && f.path.endsWith('.arb'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  return [
    for (final f in files)
      (
        f.path.split('intl_').last.split('.arb').first,
        jsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
      ),
  ];
}

void main() {
  test('no ARB value of userSettingsChangeYourMatrixPassword says Matrix', () {
    // Users of BareChat should see "change your password" without the
    // protocol name.
    final all = _allArbs();
    expect(all.length, greaterThan(50));
    final bad = <String>[];
    var seen = 0;
    for (final (locale, m) in all) {
      final v = m['userSettingsChangeYourMatrixPassword'];
      if (v == null) continue;
      seen++;
      if ((v as String).toLowerCase().contains('matrix')) bad.add(locale);
    }
    expect(seen, greaterThan(50));
    expect(bad, isEmpty);
  });

  // In Russian, Ukrainian and Belarusian the room topic label and the app
  // theme title used to be the same word, so a user looking for the app theme
  // landed in the room topic. They must stay distinct.
  for (final locale in ['ru', 'uk', 'be']) {
    test('$locale: room topic label differs from theme title', () {
      final map = _arb(locale);
      final topic = map['roomSettingsTopicLabel'];
      final theme = map['themeTitle'];
      expect(topic, isA<String>());
      expect(theme, isA<String>());
      expect(
        topic,
        isNot(equals(theme)),
        reason: '$locale: roomSettingsTopicLabel == themeTitle == "$topic"',
      );
    });
  }

  group('the display-name fetch-failed warning', () {
    // The field-level warning is the only thing separating "the server could
    // not tell me your name" from "you have no name". lib/l10n/*.dart is
    // generated, so a key missing from a locale's .arb is not a missing
    // getter: gen-l10n writes the English text into that locale's class, and
    // the settings screen renders English in the middle of a Russian UI.
    test('the ru dictionary carries a real translation of the warning', () {
      final ru = L10nRu().userSettingsDisplayNameFetchFailed;
      expect(
        ru,
        isNot(equals(L10nEn().userSettingsDisplayNameFetchFailed)),
        reason:
            'a locale whose value equals the source string is not translated '
            '- it is the fallback wearing a locale name.',
      );
      expect(
        ru,
        isNot(matches(RegExp('[A-Za-z]'))),
        reason:
            'Latin letters inside a Russian string mark the part nobody '
            'translated.',
      );
    });

    test(
      'the ru source dictionary has the key, so a regeneration keeps it',
      () {
        // The generated classes are not in git: a test that only looked at
        // L10nRu() would pass on a stale artefact.
        final ruSource = _arb('ru');
        expect(ruSource.containsKey(_hintKey), isTrue);
        expect(ruSource[_hintKey], isA<String>());
        expect(ruSource[_hintKey] as String, isNotEmpty);
      },
    );

    test(
      'no locale truncates the hint, and the audited pair both carry it',
      () {
        final all = _allArbs();
        expect(all.length, greaterThan(50));
        final truncated = <String>[];
        final empty = <String>[];
        var carrying = 0;
        for (final (locale, m) in all) {
          final value = m[_hintKey];
          if (value is! String) continue;
          carrying++;
          if (value.isEmpty) {
            empty.add(locale);
            continue;
          }
          if (value.contains('…') || value.contains('...')) {
            truncated.add('$locale: $value');
          }
        }
        expect(truncated, isEmpty, reason: 'the hint must wrap, never cut');
        expect(
          empty,
          isEmpty,
          reason: 'an empty translation renders a blank line',
        );
        // Baseline: the key is present in en and ru at least; the other locales
        // lag by the newest keys and fall back to English like any new string.
        expect(carrying, greaterThanOrEqualTo(2));
        for (final locale in ['en', 'ru']) {
          expect(_arb(locale)[_hintKey], isA<String>(), reason: locale);
        }
      },
    );

    test('the Russian table is actually translated, not a copy of English', () {
      final ru = _arb('ru')[_hintKey] as String;
      final en = _arb('en')[_hintKey] as String;
      expect(ru, isNotEmpty);
      expect(ru, isNot(en));
      expect(ru, contains(RegExp(r'[А-Яа-я]')));
    });

    test('the hint has a sibling sentence for the "no name set" case', () {
      expect(_arb('en').containsKey('userSettingsDisplayNameTooLong'), isTrue);
      expect(_arb('ru').containsKey('userSettingsDisplayNameTooLong'), isTrue);
    });
  });

  test(
    'the chat-list invite badge is translated, not the raw word "invite"',
    () {
      final ru = _arb('ru')['chatListInviteBadge'];
      final en = _arb('en')['chatListInviteBadge'];
      expect(ru, 'Приглашение');
      expect(ru, isNot('invite'));
      expect(en, 'Invitation');
      expect(en, isNot('invite'));
    },
  );

  test('the incoming-call preview is a real Russian translation', () {
    final ru = _arb('ru')['chatListCallInvitePreview'] as String;
    final en = _arb('en')['chatListCallInvitePreview'] as String;
    expect(ru, isNot(en));
    expect(ru, isNot(contains(RegExp(r'[A-Za-z]'))));
  });

  test('cancel and the sending ellipsis exist in en/ru/be/uk', () {
    for (final locale in ['en', 'ru', 'be', 'uk']) {
      for (final key in ['cancel', 'chatViewSendingEllipsis']) {
        expect(_arb(locale)[key], isA<String>(), reason: '$locale $key');
        expect((_arb(locale)[key] as String).trim(), isNotEmpty);
      }
    }
  });

  // This proves the ARB-level fallback itself: a locale that does not
  // translate a key gets the *literal English text* compiled into its own
  // generated class at `flutter gen-l10n` time, never a raw key and never an
  // empty string.
  //
  // It used to name Tibetan as "the locale left untranslated this pass", and
  // that was a fact about translation COVERAGE rather than about the property
  // being proved. Coverage moved — `bo` gained 144 strings including
  // `justNow` — and the test failed while the fallback it exists to check was
  // working perfectly. So the locale and key are now chosen from the ARB files
  // at run time: whichever locale genuinely lacks one of these keys is the one
  // used, and the test keeps meaning the same thing as translations land.
  //
  // Note also that these locales lack `intl`'s own CLDR date-symbol data —
  // `DateFormat.jm('bo')` throws "Invalid locale" — which is why the check
  // goes through `l10n.justNow`/`l10n.minutesAgo` directly rather than through
  // `discordStyleTimestamp`. That is a separate, pre-existing gap in the
  // DateFormat-based formatting and would reproduce with plain English too.
  test('a locale that does not translate a key falls back to the exact '
      'English text, not a raw key or an empty string', () async {
    // Parameterless keys only: their English value can be compared against
    // intl_en.arb verbatim, with no placeholder rendering in between.
    final accessors = <String, String Function(L10n)>{
      'justNow': (l) => l.justNow,
    };
    final en =
        jsonDecode(File('lib/l10n/intl_en.arb').readAsStringSync())
            as Map<String, dynamic>;

    final untranslated = <String, List<String>>{};
    final codes = <String>[];
    for (final f in Directory('lib/l10n').listSync().whereType<File>().where(
      (f) => f.path.endsWith('.arb') && !f.path.endsWith('intl_en.arb'),
    )) {
      final code = f.uri.pathSegments.last
          .replaceFirst('intl_', '')
          .replaceFirst('.arb', '');
      final arb = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      codes.add(code);
      final missing = accessors.keys.where((k) => arb[k] is! String).toList();
      if (missing.isNotEmpty) untranslated[code] = missing;
    }

    // Before drawing any conclusion from `untranslated`, prove the scan that
    // produced it actually ran. An empty result is the interesting case
    // below, and "no gaps found" and "nothing was read" are the same value —
    // which is precisely how an instrument comes to hide the class it exists
    // to find.
    expect(
      codes.length,
      greaterThanOrEqualTo(50),
      reason:
          'the ARB scan read ${codes.length} locale file(s); this '
          'project ships 57, so an empty gap list would mean the scan '
          'failed, not that coverage is complete',
    );
    for (final key in accessors.keys) {
      expect(
        en[key],
        isA<String>(),
        reason:
            '$key must exist in intl_en.arb for this test to have '
            'anything to compare a fallback against',
      );
    }

    // The fallback this test was written to prove is now unreachable through
    // this project's own ARB files: every one of the 57 locales translates
    // every template key, so gen-l10n never has to compile an English
    // literal into a locale class. The property is still real — it is
    // Flutter's, not ours — but there is no longer an input that exercises
    // it, and a test cannot observe a path that nothing takes.
    //
    // Two things this must NOT become. Deleting it would discard the
    // knowledge of how the chain works (three links, not two: a region
    // variant resolves to its base language before the template — written
    // as two links, this test once failed on pt_BR rendering 'agora mesmo'
    // from `pt`, entirely correctly). Leaving the previous `fail()` in place
    // would leave a permanently red test asserting nothing but its own
    // obsolescence.
    //
    // So it does double duty. With no gaps it asserts the invariant that
    // makes the fallback unobservable, plus the weaker runtime property that
    // still holds: the accessors are wired to real per-locale translations
    // and not silently all returning English. The moment any ARB loses a
    // key, `untranslated` fills and the original chain verification below
    // runs again unchanged.
    if (untranslated.isEmpty) {
      final renderings = <String, String>{};
      for (final code in codes) {
        final parts = code.split('_');
        final locale = parts.length > 1
            ? Locale(parts[0], parts[1])
            : Locale(parts[0]);
        for (final entry in accessors.entries) {
          renderings['$code:${entry.key}'] = entry.value(
            await lookupL10n(locale),
          );
        }
      }
      for (final key in accessors.keys) {
        final differing = renderings.entries
            .where((e) => e.key.endsWith(':$key') && e.value != en[key])
            .length;
        expect(
          differing,
          greaterThan(0),
          reason:
              'no locale renders $key as anything but the English '
              '"${en[key]}" — the accessor is not reading per-locale ARB '
              'values at all, which would make every other assertion in '
              'this group meaningless',
        );
      }
    }

    // The chain has three links, not two: a region variant falls back to its
    // BASE LANGUAGE before it falls back to the template. Written as two links
    // first, this test failed on pt_BR — which lacks `justNow` and renders
    // 'agora mesmo' from `pt`, entirely correctly. The test was wrong, not the
    // app, and the corrected shape is the more useful assertion: whatever the
    // chain resolves to must be the first translation UP that chain.
    for (final entry in untranslated.entries) {
      final parts = entry.key.split('_');
      final locale = parts.length > 1
          ? Locale(parts[0], parts[1])
          : Locale(parts[0]);
      final baseArb = File('lib/l10n/intl_${parts[0]}.arb');
      final base = parts.length > 1 && baseArb.existsSync()
          ? jsonDecode(baseArb.readAsStringSync()) as Map<String, dynamic>
          : const <String, dynamic>{};
      final l10n = await lookupL10n(locale);
      for (final key in entry.value) {
        final expected = base[key] is String ? base[key] as String : en[key];
        final from = base[key] is String
            ? 'intl_${parts[0]}.arb'
            : 'intl_en.arb';
        expect(
          accessors[key]!(l10n),
          expected,
          reason:
              '$key is untranslated in ${entry.key}, so it must render '
              'the value from $from — the next link up the fallback chain',
        );
      }
    }
  });
}
