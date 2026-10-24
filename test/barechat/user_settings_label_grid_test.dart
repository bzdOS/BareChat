// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// One grid on the settings screen: a section's label and the content under it
// share a single left edge.
//
// The screen mixed three alignments inside one section. The labels sat at the
// content edge plus a four-pixel nudge, the rows under them were centred in the
// page, and the explanatory paragraphs went back to the left again — so reading
// down a section meant the eye jumped left, to the middle, and back. That is
// what the device screenshot of the settings screen shows: "Аватар" hard
// against the left, its avatar floating in the middle of the page, the caption
// drifting off to the middle too.
//
// This pins the axis structurally instead of by pixels of a screenshot: for
// every label/content pair on the screen, the two left edges are the same
// number and the label is above its content. A label that moves, or content
// that drifts back to the centre, fails here.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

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

  Future<void> pumpSettings(WidgetTester tester) async {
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
  }

  /// The grid's axis, taken from a label: a label is what the rows under it
  /// have to line up with, so it defines the axis rather than the other way
  /// round.
  double axis(WidgetTester tester) =>
      tester.getRect(find.text(L10nEn().userSettingsAvatarLabel)).left;

  void expectSameAxis(
    WidgetTester tester,
    String label,
    Finder labelFinder,
    Finder contentFinder,
  ) {
    final labelRect = tester.getRect(labelFinder);
    final contentRect = tester.getRect(contentFinder.first);
    expect(
      contentRect.left,
      closeTo(labelRect.left, 0.5),
      reason:
          '"$label" sits at x=${labelRect.left} and the content under it at '
          'x=${contentRect.left}: one grid means one axis, not a label pinned '
          'left and a row floating in the middle of the page',
    );
    expect(
      contentRect.top,
      greaterThanOrEqualTo(labelRect.bottom),
      reason: '"$label" must sit above the content it labels, not beside it',
    );
  }

  testWidgets(
    'every settings section keeps one left edge, label over content',
    (tester) async {
      await pumpSettings(tester);

      // The avatar's own circle draws a 2px border and carries 2px of padding,
      // so its content starts a few pixels inside the control; the control's
      // left edge is the row's left edge, not the bitmap's.
      final avatarRow = find.ancestor(
        of: find.byType(BCAvatar).first,
        matching: find.byType(Material),
      );
      expect(
        tester.getRect(avatarRow.first).left,
        closeTo(axis(tester), 0.5),
        reason:
            'the avatar control must start on the section axis, like every '
            'other row: the caption and the note under it do',
      );
      expect(
        tester.getRect(find.byType(BCAvatar).first).top,
        greaterThanOrEqualTo(
          tester.getRect(find.text(L10nEn().userSettingsAvatarLabel)).bottom,
        ),
        reason: 'the label sits above the control it labels',
      );
      expectSameAxis(
        tester,
        'session label',
        find.text(L10nEn().userSettingsSessionLabel),
        find.text(L10nEn().userSettingsSyncAutomaticExplanation),
      );
      expectSameAxis(
        tester,
        'avatar caption',
        find.text(L10nEn().userSettingsAvatarLabel),
        find.text(L10nEn().userSettingsTapAvatarToChange),
      );
    },
  );

  testWidgets('nothing in the profile section is centred while its label is left', (
    tester,
  ) async {
    await pumpSettings(tester);

    final left = axis(tester);
    // The rows the audit called out: the avatar control, the caption under it,
    // the profile-visibility note, the server line, the sync-status row and the
    // account-id line. Each of them was a `Center` inside a left-aligned
    // section.
    final rows = <String, Finder>{
      // 4px of the avatar's own border+padding, hence the wider tolerance in
      // the loop below.
      'avatar control': find.byType(BCAvatar).first,
      'avatar caption': find.text(L10nEn().userSettingsTapAvatarToChange),
      'profile visibility note': find.text(
        L10nEn().userSettingsProfileInfoVisible,
      ),
      'server line': find.textContaining('example.org').first,
      'sync note': find.text(L10nEn().userSettingsSyncAutomaticExplanation),
    };

    for (final entry in rows.entries) {
      final rect = tester.getRect(entry.value);
      final tolerance = entry.key == 'avatar control' ? 4.5 : 0.5;
      expect(
        rect.left,
        closeTo(left, tolerance),
        reason:
            '${entry.key} starts at x=${rect.left} while the section axis is '
            'x=$left — the section it belongs to is left-aligned, so its rows '
            'are too',
      );
    }
  });
}
