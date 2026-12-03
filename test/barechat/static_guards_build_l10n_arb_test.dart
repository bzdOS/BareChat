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

    test('the ru source dictionary has the key, so a regeneration keeps it', () {
      // The generated classes are not in git: a test that only looked at
      // L10nRu() would pass on a stale artefact.
      final ruSource = _arb('ru');
      expect(ruSource.containsKey(_hintKey), isTrue);
      expect(ruSource[_hintKey], isA<String>());
      expect(ruSource[_hintKey] as String, isNotEmpty);
    });

    test('no locale truncates the hint, and the audited pair both carry it', () {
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
      expect(empty, isEmpty, reason: 'an empty translation renders a blank line');
      // Baseline: the key is present in en and ru at least; the other locales
      // lag by the newest keys and fall back to English like any new string.
      expect(carrying, greaterThanOrEqualTo(2));
      for (final locale in ['en', 'ru']) {
        expect(_arb(locale)[_hintKey], isA<String>(), reason: locale);
      }
    });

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
}
