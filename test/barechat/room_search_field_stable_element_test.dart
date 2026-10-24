// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
// Regression test for the in-chat search field (chat_view.dart).
//
// The field used to be built in two shapes: a Tooltip wrapper while the
// controller was empty, the bare field once it was not. Same controller, same
// focus node, different subtree — so the first typed character rebuilt the
// TextField's element and took the IME connection with it. Measured on a real
// Android session, nine characters sent with `adb input text` left four in the
// field ("PROB") and every later key was dropped while the field still
// reported focus=true. The same nine went in whole when the panel was
// reopened first, which is the signature of a lost keyboard rather than a
// filter or a length limit.
//
// What is pinned here is the invariant, not the workaround: the field's element
// must be the SAME widget before and after typing, because a widget whose
// identity changes on the first keystroke is a widget that loses the keyboard
// it was already talking to — the same failure the login wizard had (dd44703).
// Checking element identity rather than pixels or text keeps this a unit test:
// it needs no device, and it fails if the shape-swap is ever reintroduced, even
// by a well-meaning refactor that reintroduces some other condition on
// _searchCtrl.text.
//
// NOT skip:ped — this is a defect that reached a user's screen, and the fix is
// invisible in review precisely because deleting a ternary looks harmless.

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _roomId = '!doesnotexist:localhost';

Future<void> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: const BCChatView(roomId: _roomId),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  setUp(() {
    RecordPlatform.instance = _NoopRecordPlatform();
  });

  testWidgets('the in-chat search field is the same element before and after '
      'typing, so it cannot lose the IME connection', (
    WidgetTester tester,
  ) async {
    await _pump(tester);

    // Open the search panel the way the app bar's button does.
    final opened = find.bySemanticsLabel(RegExp('Search|Поиск'));
    expect(
      opened,
      findsWidgets,
      reason: 'the search affordance must be reachable to open the panel',
    );
    await tester.tap(opened.first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // The room shows two text fields once the panel is open: the search field
    // and the composer. The search one is picked by its focus node's debug
    // label, which chat_view.dart names 'chat_search_field' — picking
    // "the first TextField" would silently start asserting about the composer.
    final field = find.byWidgetPredicate(
      (w) =>
          w is TextField &&
          w.focusNode != null &&
          w.focusNode!.debugLabel == 'chat_search_field',
    );
    expect(
      field,
      findsOneWidget,
      reason:
          'the panel must expose the search field, tagged chat_search_field',
    );

    // Identity of the FIELD ELEMENT, not of a wrapper: this is the object
    // whose element gets rebuilt when the surrounding subtree is swapped.
    final before = tester.element(field);
    final textFieldBefore = tester.widget<TextField>(field);
    final controllerBefore = textFieldBefore.controller;
    final focusNodeBefore = textFieldBefore.focusNode;

    // Type into it the way the IME does: one character at a time, each one
    // APPENDED to what is already there. enterText() replaces the whole value,
    // so the accumulating text is built explicitly — otherwise this would
    // assert about the last character alone and prove nothing.
    final typed = StringBuffer();
    for (final ch in 'PROBE'.split('')) {
      typed.write(ch);
      await tester.enterText(field, typed.toString());
      await tester.pump(const Duration(milliseconds: 120));
    }

    final after = tester.element(field);
    final textFieldAfter = tester.widget<TextField>(field);
    final controllerAfter = textFieldAfter.controller;
    final focusNodeAfter = textFieldAfter.focusNode;

    // (1) The element must not have been replaced. This is the assertion that
    // fails when the Tooltip-while-empty branch comes back.
    expect(
      identical(before, after),
      isTrue,
      reason:
          'the field was rebuilt on the first keystroke: its element was '
          'replaced, which is what dropped the IME connection on device '
          '(four of nine characters landed, then input stopped while focus '
          'stayed true)',
    );

    // (2) The controller and focus node must be the same objects, i.e. the
    // subtree swap cannot have come with fresh state either.
    expect(
      identical(controllerBefore, controllerAfter),
      isTrue,
      reason: 'the controller was replaced while typing',
    );
    expect(
      identical(focusNodeBefore, focusNodeAfter),
      isTrue,
      reason: 'the focus node was replaced while typing',
    );

    // (3) And the text must actually have arrived — the invariant above is
    // only worth anything if input still works.
    expect(
      controllerAfter?.text,
      'PROBE',
      reason: 'all five characters must be in the field',
    );
  });

  testWidgets('the search field survives a long burst without truncating it', (
    WidgetTester tester,
  ) async {
    await _pump(tester);
    final opened = find.bySemanticsLabel(RegExp('Search|Поиск'));
    expect(opened, findsWidgets);
    await tester.tap(opened.first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final field = find.byWidgetPredicate(
      (w) =>
          w is TextField &&
          w.focusNode != null &&
          w.focusNode!.debugLabel == 'chat_search_field',
    );
    expect(field, findsOneWidget);
    const nine = 'PROBE593XY';
    final typed = StringBuffer();
    for (final ch in nine.split('')) {
      typed.write(ch);
      await tester.enterText(field, typed.toString());
      await tester.pump(const Duration(milliseconds: 60));
    }
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      tester.widget<TextField>(field).controller?.text,
      nine,
      reason:
          'nine characters in, nine characters out — the device run that '
          'motivated this stopped at four',
    );
  });
}
