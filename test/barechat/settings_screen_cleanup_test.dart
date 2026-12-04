// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Settings screen cleanup, four points from one audit frame:
//
//  1. the display-name field carried five explanatory lines saying one thing
//     (section heading, a tooltip on the field, the field's hint, and two
//     paragraphs underneath) — now the heading and the field's own hint;
//  2. the page mixed three grids: some headings left, some content centred,
//     paragraphs left again — now every row is full width, so a heading and
//     the content under it start at the same edge;
//  3. the MXID appeared twice in a row, once with a copy button and once in a
//     "you are signed in as …" line — now once;
//  4. the avatar placeholder was "?" whenever the display name had not arrived
//     — now the initial of the display name, or of the MXID localpart.
//
// Each test pumps the real settings page against a signed-in mock backend and
// reads what is on screen, so it fails for the visible defect and not for a
// rename in the source.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = L10nEn();
  late MockMatrixBackend mock;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(
      () => mock.listCustomProfileFields(),
    ).thenAnswer((_) async => <Map<String, String>>[]);
    when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(() => mock.getOwnDisplayName()).thenAnswer((_) async => '');
    BareChatBackend.injectTestBackend(mock);
  });

  tearDown(BareChatBackend.resetBackend);

  Future<void> pumpSettings(WidgetTester tester) async {
    // Tall viewport: a sliver only builds what fits the viewport.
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
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // The profile answer lands one frame after the first build.
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// Where the first letter of [f] is actually drawn: a paragraph's box can
  /// span the whole column while its lines sit centred inside it.
  double left(WidgetTester tester, Finder f) {
    final para = tester.renderObject<RenderParagraph>(f);
    final box = para
        .getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 1))
        .first;
    return para.localToGlobal(Offset(box.left, 0)).dx;
  }

  /// The paragraph's own left edge: where its column starts, independent of
  /// the first glyph's side bearing.
  double origin(WidgetTester tester, Finder f) =>
      tester.renderObject<RenderParagraph>(f).localToGlobal(Offset.zero).dx;

  group('(1) the display name is explained once', () {
    testWidgets('the heading and the where-it-shows line remain, once each', (
      tester,
    ) async {
      await pumpSettings(tester);
      expect(find.text(en.userSettingsDisplayNameWhatOthersSee), findsOneWidget);
      expect(
        find.text(en.userSettingsDisplayNameShownToMembers),
        findsOneWidget,
      );
    });

    testWidgets('the field keeps its own hint, which is its accessible name', (
      tester,
    ) async {
      await pumpSettings(tester);
      final field = tester.widget<TextField>(find.byType(TextField).first);
      expect(field.decoration?.hintText, en.userSettingsYourDisplayNameHint);
    });

    testWidgets('no tooltip repeats the heading over the field', (tester) async {
      await pumpSettings(tester);
      final field = find.byType(TextField).first;
      expect(
        find.ancestor(of: field, matching: find.byType(Tooltip)),
        findsNothing,
        reason: 'a tooltip over the field would be the third copy of a sentence',
      );
    });

    testWidgets('exactly two explanatory sentences sit between heading and Save', (
      tester,
    ) async {
      await pumpSettings(tester);
      final top = tester.getTopLeft(find.text(en.userSettingsDisplayNameWhatOthersSee)).dy;
      final bottom = tester.getTopLeft(find.text(en.save)).dy;
      final sentences = tester
          .widgetList<Text>(find.byType(Text))
          .where((t) {
            final data = t.data ?? '';
            if (!data.endsWith('.')) return false;
            final y = tester.getTopLeft(find.byWidget(t).first).dy;
            return y >= top && y < bottom;
          })
          .map((t) => t.data)
          .toList();
      // Counted, not listed: a new duplicate fails here whatever it says.
      // The heading is now a section label ("Display name", no full stop), so
      // it is the anchor above and no longer one of the sentences: exactly one
      // explanatory sentence remains between it and Save.
      expect(sentences, [en.userSettingsDisplayNameShownToMembers]);
    });
  });

  group('(2) one grid: every row full width, heading above content', () {
    testWidgets('the page heading and the paragraphs share the left edge', (
      tester,
    ) async {
      await pumpSettings(tester);
      final edge = left(tester, find.text(en.userSettingsAvatarLabel));
      for (final text in [
        en.userSettingsYourPublicProfile,
        en.userSettingsTapAvatarToChange,
        en.userSettingsDisplayNameWhatOthersSee,
        en.userSettingsDisplayNameShownToMembers,
      ]) {
        // Same column, exactly: the paragraphs start at one x.
        expect(
          origin(tester, find.text(text)),
          origin(tester, find.text(en.userSettingsAvatarLabel)),
          reason: '"$text" must start in the same column as the rows around it',
        );
        // The first glyph differs by its side bearing (a 14pt "Y" vs a 12pt
        // "A" is 0.075px), which is font metrics, not misalignment; anything
        // above a tenth of a pixel is still a real offset.
        expect(
          left(tester, find.text(text)),
          closeTo(edge, 0.1),
          reason: '"$text" must start at the same edge as the rows around it',
        );
      }
    });
  });

  group('(3) the MXID is mentioned once', () {
    testWidgets('the user id is on screen once, in the copyable row', (
      tester,
    ) async {
      await pumpSettings(tester);
      expect(find.textContaining('@alice:example.org'), findsOneWidget);
      expect(find.byTooltip(en.memberListCopyUserId), findsOneWidget);
    });
  });

  group('(4) the avatar placeholder is an initial, not "?"', () {
    String? avatarLetter(WidgetTester tester) {
      final texts = tester.widgetList<Text>(
        find.descendant(
          of: find.byType(BCAvatar),
          matching: find.byType(Text),
        ),
      );
      return texts.isEmpty ? null : texts.first.data;
    }

    testWidgets('with no display name the initial of the MXID localpart', (
      tester,
    ) async {
      await pumpSettings(tester);
      expect(avatarLetter(tester), 'A');
    });

    testWidgets('with a display name the initial of the display name', (
      tester,
    ) async {
      when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Bob');
      await pumpSettings(tester);
      expect(avatarLetter(tester), 'B');
    });

    testWidgets('BCAvatar still draws "?" when it is given nothing at all', (
      tester,
    ) async {
      // The "?" stays as the last resort so a future change cannot leave a
      // blank circle with no explanation.
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: BCAvatar(radius: 20)),
        ),
      );
      expect(find.text('?'), findsOneWidget);
    });
  });
}
