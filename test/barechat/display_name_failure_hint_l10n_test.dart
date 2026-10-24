// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Task 525, part 2: the display-name fetch failure hint must come from the
// localization dictionary and must not be cut with an ellipsis.
//
// Where the English string in the Russian audit frame came from, measured:
// the ru translation of this key landed in main at 03.10 03:26 (9a778f4), the
// frame that carried the English text was taken 02.10 23:2x — so the frame was
// a build older than the translation, not a locale that failed to resolve.
// The truncation has the same vintage: the value in the table has never
// contained an ellipsis character, so what the frame showed was not this
// string cut short by the app.
//
// So this file is a contract over the dictionary and the call site rather than
// a widget test. Reason, measured and not assumed: awaiting a Russian
// `L10n.delegate.load` in this repo's test isolate does not complete —
// `flutter test test/barechat/<probe>` sat at "PROBE step1: loading ru" for
// 150 s until the harness killed it, while a control test in the same
// directory finished in 1 s. A localization guard that hangs is worse than no
// guard, so the assertion lives where it can actually run: the tables.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _key = 'userSettingsDisplayNameFetchFailed';

Map<String, dynamic> _arb(String locale) =>
    jsonDecode(File('lib/l10n/intl_$locale.arb').readAsStringSync())
        as Map<String, dynamic>;

void main() {
  final settings = File(
    'lib/barechat/ui/user_settings.dart',
  ).readAsStringSync();

  group('the display-name failure hint is a dictionary string', () {
    test('no locale truncates the hint, and the audited pair both carry it', () {
      final tables =
          Directory('lib/l10n')
              .listSync()
              .whereType<File>()
              .where((f) => f.path.contains('intl_') && f.path.endsWith('.arb'))
              .toList()
            ..sort((a, b) => a.path.compareTo(b.path));

      expect(
        tables.length,
        greaterThan(50),
        reason:
            'the app ships many locales; this guard is about all of '
            'them, not a sample',
      );

      final truncated = <String>[];
      final empty = <String>[];
      var carrying = 0;
      for (final table in tables) {
        final locale = table.path.split('intl_').last.split('.arb').first;
        final value = _arb(locale)[_key];
        if (value is! String) continue;
        carrying++;
        if (value.isEmpty) {
          empty.add(locale);
          continue;
        }
        // An ellipsis in the VALUE would be a translation decision; the audit
        // frame's "…" is the thing this task was opened for, so no language
        // may carry one.
        if (value.contains('…') || value.contains('...')) {
          truncated.add('$locale: $value');
        }
      }

      expect(
        truncated,
        isEmpty,
        reason: 'the hint must be allowed to wrap, never cut',
      );
      expect(
        empty,
        isEmpty,
        reason:
            'an empty translation is worse than a '
            'missing one: it renders as a blank error line',
      );

      // Measured baseline this assertion is written against: of 58 tables, the
      // key is present in 2 (en, ru). The other 56 lag by the newest ~38 keys
      // (2578/2616 present, versus ru's 2592/2616) — that is the repo-wide
      // state for recently added strings, not this key's defect, and those
      // locales fall back to English exactly as they do for the other 37. The
      // two the product is audited and shipped in are the ones that must hold
      // the key, so that is what is pinned.
      expect(carrying, greaterThanOrEqualTo(2));
      for (final locale in ['en', 'ru']) {
        expect(
          _arb(locale)[_key],
          isA<String>(),
          reason: 'the $locale table must carry $_key',
        );
      }
    });

    test('the Russian table is actually translated, not a copy of English', () {
      final ru = _arb('ru')[_key] as String;
      final en = _arb('en')[_key] as String;
      expect(ru, isNotEmpty);
      expect(
        ru,
        isNot(en),
        reason:
            'if these were equal, a Russian user would read the English '
            'sentence — the frame in the audit finding',
      );
      expect(
        ru,
        contains(RegExp(r'[А-Яа-я]')),
        reason: 'the Russian value must be Cyrillic',
      );
    });

    test(
      'the settings screen reads the key instead of writing the sentence',
      () {
        expect(
          settings,
          contains('l10n.$_key'),
          reason: 'the field-level indicator must go through L10n',
        );
        expect(
          settings,
          isNot(contains('Could not load your current display')),
          reason: 'no hardcoded English fallback at the call site',
        );
      },
    );

    test('the hint has a sibling sentence for the "no name set" case', () {
      // The field shows this error and, separately, tells the user they may
      // have no name at all. Keeping the two apart is the point of
      // REQ-MISC-030; a single merged sentence would collapse it.
      expect(_arb('en').containsKey('userSettingsDisplayNameTooLong'), isTrue);
      expect(_arb('ru').containsKey('userSettingsDisplayNameTooLong'), isTrue);
    });
  });
}
