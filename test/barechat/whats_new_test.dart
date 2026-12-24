// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The What's New sheet used to list the internal feature titles of
// requirements/features.xml (hundreds of English lines written for developers).
// It now shows the release notes of the installed version, from
// requirements/release_notes.xml, and a version without notes has no entry.
import 'dart:io';

import 'package:barechat/barechat/features/whats_new.dart';
import 'package:barechat/barechat/generated/features.g.dart';
import 'package:barechat/barechat/generated/release_notes.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:xml/xml.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  void installed(String version) => PackageInfo.setMockInitialValues(
    appName: 'BareChat',
    packageName: 'barechat',
    version: version,
    buildNumber: '1',
    buildSignature: '',
  );

  Future<void> pump(WidgetTester tester, String language, Widget home) async {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // the localizations are deferred libraries: load them outside the fake clock
    await tester.runAsync(() => L10n.delegate.load(Locale(language)));
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(language),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: home,
      ),
    );
    await tester.pumpAndSettle();
  }

  List<String> shownUnder(String id) => [
    for (final element
        in find
            .descendant(
              of: find.bySemanticsIdentifier(id),
              matching: find.byType(Text),
            )
            .evaluate())
      (element.widget as Text).data ?? '',
  ];

  for (final language in ['en', 'ru']) {
    testWidgets(
      'the sheet shows the notes of the installed version ($language)',
      (tester) async {
        installed('0.7.0');
        await pump(tester, language, const WhatsNewSheet());

        final expected = [
          for (final note in releaseNotesFor('0.7.0'))
            language == 'ru' ? note.ru : note.en,
        ];
        expect(expected, isNotEmpty);
        expect(
          find.bySemanticsIdentifier(WhatsNewIds.note),
          findsNWidgets(expected.length),
        );
        expect(shownUnder(WhatsNewIds.note), expected);

        final internal = {
          for (final f in kFeatures) ...[f.title, f.description, f.issue],
        };
        expect(
          shownUnder(WhatsNewIds.notes).where(internal.contains),
          isEmpty,
          reason: 'strings of features.xml must not reach the screen',
        );
      },
    );
  }

  for (final (version, entries) in [('0.0.1', 0), ('0.7.0', 1)]) {
    testWidgets('settings entry for version $version: $entries', (
      tester,
    ) async {
      installed(version);
      await pump(
        tester,
        'en',
        Scaffold(body: WhatsNewButton(onPressed: () {})),
      );
      expect(
        find.bySemanticsIdentifier(UserSettingsIds.whatsNew),
        findsNWidgets(entries),
      );
    });
  }

  test('every note is in both languages, without internal numbers', () {
    final internal = RegExp(r'#\d|FC |REQ-');
    for (final notes in kReleaseNotes.values) {
      for (final note in notes) {
        expect(note.en, isNotEmpty);
        expect(note.ru, matches(RegExp('[а-яё]')));
        expect(internal.hasMatch('${note.en} ${note.ru}'), isFalse);
      }
    }
  });

  test('release_notes.g.dart matches release_notes.xml', () {
    final xml = XmlDocument.parse(
      File('requirements/release_notes.xml').readAsStringSync(),
    );
    expect(
      {
        for (final release in xml.rootElement.findElements('release'))
          release.getAttribute('version')!: [
            for (final note in release.findElements('note'))
              [
                note.getElement('en')!.innerText.trim(),
                note.getElement('ru')!.innerText.trim(),
              ],
          ],
      },
      {
        for (final entry in kReleaseNotes.entries)
          entry.key: [
            for (final note in entry.value) [note.en, note.ru],
          ],
      },
    );
  });
}
