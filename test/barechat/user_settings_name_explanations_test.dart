// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The display-name field on the settings screen came with five lines
// explaining what a display name is. Three of them said the same thing —
// that it is public, in rooms — in three different sentences, stacked around
// the field they were explaining. A user looking for their name had to read
// past three identical paragraphs to reach the field.
//
// Two facts survive, because they are two different facts: what a display name
// is (what others see) and where it turns up (beside your messages). This
// pins the count so the explanation cannot quietly grow back one line at a
// time, each addition looking harmless on its own.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

/// Every sentence this screen has ever used to explain the display name. The
/// three dropped ones stay listed here on purpose: a key that is no longer
/// rendered is exactly what `findsNothing` has to be able to say.
const _explanations = <String>[
  'whatOthersSee',
  'isPublic',
  'othersSeeThisName',
  'publicInRooms',
  'shownToMembers',
];

// The three dropped sentences are literals on purpose: their arb keys were
// deleted with the sentences (nothing rendered them), but the pin must still be
// able to say "this text is not on screen" if someone writes it back.
String _textFor(String which) => switch (which) {
  'whatOthersSee' => L10nEn().userSettingsDisplayNameWhatOthersSee,
  'isPublic' => 'Display name is public.',
  'othersSeeThisName' => 'Others see this name in rooms.',
  'publicInRooms' => 'Your display name is public in rooms.',
  'shownToMembers' => L10nEn().userSettingsDisplayNameShownToMembers,
  _ => throw ArgumentError('unknown explanation: $which'),
};

/// The two that carry a fact the others repeat.
const _kept = <String>['whatOthersSee', 'shownToMembers'];

/// The three that all say "it is public, in rooms".
const _dropped = <String>['isPublic', 'othersSeeThisName', 'publicInRooms'];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mock;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice A');
    when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(
      () => mock.listCustomProfileFields(),
    ).thenAnswer((_) async => <Map<String, String>>[]);
    BareChatBackend.injectTestBackend(mock);
  });

  tearDown(BareChatBackend.resetBackend);

  testWidgets('the display-name field is explained twice, not five times', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCUserSettings(),
      ),
    );
    await tester.pumpAndSettle();

    for (final kept in _kept) {
      expect(
        find.text(_textFor(kept)),
        findsOneWidget,
        reason: '$kept says something the others do not: it has to survive.',
      );
    }
    for (final dropped in _dropped) {
      expect(
        find.text(_textFor(dropped)),
        findsNothing,
        reason:
            '$dropped repeats what another line already says. Removing '
            'it is the point of this test; putting it back is a regression '
            'of the same finding.',
      );
    }

    var rendered = 0;
    for (final which in _explanations) {
      if (find.text(_textFor(which)).evaluate().isNotEmpty) rendered++;
    }
    expect(
      rendered,
      lessThanOrEqualTo(2),
      reason:
          'at most two explanations, whatever wording they carry: a third '
          'line is the shape this screen had before, and it returns one '
          'sentence at a time',
    );
  });
}
