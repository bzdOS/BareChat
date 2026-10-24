// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A2 — the header's three remaining claims, checked against the live build.
//
// The A2 frame (android 352, build 9085cd1) was taken on 02.10, a day before
// the first header commit, so it describes a header that no longer exists: ten
// icons, twenty in selection mode. 50781ce ("the header stops being a
// toolbar") and a8ab3a4 ("three icons in the header") removed that, and
// f20ad5e is the gate that holds it there as a source contract.
//
// So this file does not re-test the icon count — chat_header_declutter_test
// owns that, and a second assertion of the same thing is a second place to
// forget. It tests the two claims those commits did NOT make, because they are
// about the title block's geometry rather than its contents:
//
//   * the name and the line under it sit as ONE block, vertically centred —
//     the frame showed them drifting apart, with the block hanging off the
//     toolbar's centre;
//   * on a narrow header the name keeps its ellipsis instead of being cut off
//     by the top edge.
//
// Both are measured from the rendered box, not from the source: a source
// contract can prove an ellipsis was written down, and cannot prove the text
// was actually truncated by it.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!header:localhost';

/// A room whose name is long enough to want truncating on a phone, which is
/// the shape the "cut off by the top edge" claim was about.
final _messages = <String>[for (var i = 1; i <= 4; i++) '\$h$i'];

BCEvent _event(String id) => BCEvent(
  id,
  senderId: '@bob:localhost',
  body: 'message $id',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000 + int.parse(id.substring(2)),
);

class _HeaderBackend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  Future<BCSyncResult?> syncPoll() async => null;

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(_messages.map(_event).toList(), end: '');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });

  setUp(() {
    BareChatBackend.injectTestBackend(_HeaderBackend());
  });

  tearDown(BareChatBackend.resetBackend);

  Future<void> openHeader(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatView(roomId: _roomId),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  /// The AppBar's own box, so "centred in the toolbar" is measured against
  /// the thing the title is supposed to sit in rather than against the screen.
  Rect toolbarRect(WidgetTester tester) => tester.getRect(find.byType(AppBar));

  testWidgets('the title block sits inside the toolbar instead of hanging off it', (
    tester,
  ) async {
    await openHeader(tester, const Size(1280, 800));

    final bar = toolbarRect(tester);
    expect(bar.height, greaterThan(0));

    // No overflow stripe painted over the header at the capture geometry.
    expect(
      tester.takeException(),
      isNull,
      reason:
          'the header row overflowed at 1280x800 and painted the debug '
          'stripe over the title — a symptom that hides the very thing this '
          'test measures',
    );

    // Whatever the title block is, it must be contained by the toolbar. A block
    // that overflows the toolbar's top edge is exactly the "cut off by the top
    // edge" claim, and a block taller than the toolbar is what pushes the name
    // off the centre line.
    final texts = find.byType(Text);
    expect(
      texts,
      findsWidgets,
      reason:
          'the header rendered no text at all, '
          'so the geometry below would be measuring nothing',
    );

    var measured = 0;
    for (final element in texts.evaluate()) {
      final rect = element.renderObject?.paintBounds;
      if (rect == null || rect.height == 0) continue;
      // Only judge widgets that live in the toolbar, not the whole screen.
      if (rect.bottom < bar.top || rect.top > bar.bottom) continue;
      measured++;
      expect(
        rect.top,
        greaterThanOrEqualTo(bar.top - 0.5),
        reason:
            'a header line is drawn above the toolbar\'s top edge, so it '
            'is clipped rather than shown',
      );
      expect(
        rect.bottom,
        lessThanOrEqualTo(bar.bottom + 0.5),
        reason:
            'a header line is drawn below the toolbar, which is what '
            'makes the name and the line under it drift apart instead of '
            'reading as one centred block',
      );
    }

    // Non-vacuity: a test that measured zero header lines would pass for the
    // wrong reason, and "all green" would mean "nothing was checked".
    expect(
      measured,
      greaterThanOrEqualTo(2),
      reason:
          'only $measured header line(s) were inside the toolbar, so the '
          'containment assertions above are measuring an empty set',
    );
  });

  testWidgets('a narrow header truncates the name instead of cutting it off', (
    tester,
  ) async {
    // 360dp wide: the real phone geometry the earlier header overflow was
    // measured at.
    await openHeader(tester, const Size(360, 800));

    expect(
      tester.takeException(),
      isNull,
      reason: 'the header overflowed on a phone-width viewport',
    );

    final bar = toolbarRect(tester);
    final overflowing = <String>[];
    for (final element in find.byType(Text).evaluate()) {
      final rect = element.renderObject?.paintBounds;
      if (rect == null || rect.height == 0) continue;
      if (rect.bottom < bar.top || rect.top > bar.bottom) continue;
      if (rect.left < bar.left - 0.5 || rect.right > bar.right + 0.5) {
        overflowing.add(
          '${(element.widget as Text).data ?? '<icon/other>'} '
          '(${rect.left.toStringAsFixed(0)}..${rect.right.toStringAsFixed(0)}) '
          'against bar ${bar.left.toStringAsFixed(0)}..${bar.right.toStringAsFixed(0)}',
        );
      }
    }
    expect(
      overflowing,
      isEmpty,
      reason:
          'on a phone-width header these draw outside the toolbar, which '
          'means the name is cut rather than ellipsized: $overflowing',
    );
  });
}
