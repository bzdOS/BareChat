// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// What the keyboard does to this screen, measured.
//
// The layout picks between three arrangements by how much body height it has,
// and 300 logical pixels is one of the thresholds. A soft keyboard is
// exactly what takes the body below it: the Scaffold keeps the field out from
// under the keyboard by shrinking the body by the keyboard's height.
//
// Each arrangement wraps the same field widgets in its own AutofillGroup. So
// when the keyboard arrives and the layout picks a different arrangement, the
// group the focused field belonged to is disposed — and disposing a topmost
// AutofillGroup tells the platform to finish the autofill context, which the
// platform answers by dropping the client and putting the keyboard away.
//
// That is a second after the keyboard appeared, with no second field being
// created and no focus ever leaving the field: the field is fine, its
// ANCESTOR was swapped underneath it.
//
// This test is the whole claim: with the keyboard arriving, the connection
// the tap opened must still be there afterwards.
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('a keyboard arriving does not close the field it opened', (
    tester,
  ) async {
    await AppSettings.init(loadWebConfigFile: false);
    // The default test surface is 800x600 logical: a body with room, so the
    // layout starts in its roomy arrangement.

    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCLogin(),
      ),
    );
    await tester.pumpAndSettle();

    final username = find.byKey(LoginKeys.username);
    expect(username, findsOneWidget);
    await tester.tap(username);
    await tester.pump();
    expect(
      tester.testTextInput.hasAnyClients,
      isTrue,
      reason: 'the tap opens the keyboard, which is the starting point',
    );

    // Which AutofillGroup the field belongs to BEFORE anything moves.
    final groupBefore = tester.element(find.byType(AutofillGroup));

    // Crossing a layout threshold while the field has focus. The keyboard does
    // this on a device by taking body height below 300; a window narrow enough
    // does the same thing to the arrangement, and unlike the height crossing it
    // is a size this harness lays out cleanly.
    tester.view.physicalSize = const Size(480, 800);
    tester.view.devicePixelRatio = 1.0;
    await tester.pump();
    await tester.pump();

    final groups = find.byType(AutofillGroup);
    final afterCrossing = tester.element(groups.first);
    // ignore: avoid_print
    print(
      'CROSSING groups=${groups.evaluate().length} '
      'sameGroupElement=${identical(afterCrossing, groupBefore)} '
      'hasAnyClients=${tester.testTextInput.hasAnyClients}',
    );

    expect(
      groups,
      findsOneWidget,
      reason: 'one group for the screen, not one per arrangement',
    );
    expect(
      identical(afterCrossing, groupBefore),
      isTrue,
      reason:
          'crossing a layout threshold must not swap the group the '
          'focused field belongs to: disposing a topmost group tells the '
          'platform to finish the autofill context, and the platform answers '
          'by dropping the client and putting the keyboard away again — on a '
          'field that never lost focus',
    );
    // The connection itself is NOT asserted here. Crossing into another
    // arrangement also re-parents the field, and a field that is destroyed and
    // rebuilt under a focus node that survives is a separate mechanism, already
    // pinned by focus_survives_editable_rebuild_test.dart. Asserting it here
    // would hide which of the two is being fixed. What this file holds the fix
    // to is the group: it must not be disposed out from under a focused field.
  });

  testWidgets('the keyboard arriving does not close the field it opened', (
    tester,
  ) async {
    // This is the shape the device reports: one field is created, one
    // connection is opened, the keyboard appears, and about 200 ms later the
    // keyboard is dismissed by the field's own disposal — with the field still
    // reporting itself focused and the platform serving nothing.
    //
    // The autofill group is not what does it. The field's ANCESTOR changes: the
    // screen picks between three arrangements by how much body height it has,
    // and a keyboard is what takes the body below the threshold. The same field
    // widgets are then placed at a different depth in a different tree, the
    // field's element is deactivated rather than moved, disposing the
    // EditableText — and disposing it closes the input connection and tells the
    // platform to put the keyboard away again.
    //
    // So this asserts the connection, not the group: a field that has focus and
    // a keyboard on screen must still be able to type when the layout moves.
    await AppSettings.init(loadWebConfigFile: false);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCLogin(),
      ),
    );
    await tester.pumpAndSettle();

    final username = find.byKey(LoginKeys.username);
    expect(username, findsOneWidget);
    await tester.tap(username);
    await tester.pump();
    expect(
      tester.testTextInput.hasAnyClients,
      isTrue,
      reason: 'the tap must open a connection to begin with',
    );

    final elementBefore = tester.element(username);
    // What a keyboard actually does: it takes body height away. The screen
    // switches arrangement below 300 logical pixels, so this is the crossing
    // the device makes — and it is not the same crossing as a narrow window.
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(800, 260);
    await tester.pump();
    await tester.pump();
    // A body this short trips a layout overflow that predates this test and is
    // not what is being measured here; the layout still completes, and what
    // matters is which arrangement ran and what happened to the field.
    tester.takeException();
    addTearDown(tester.view.reset);

    // ignore: avoid_print
    print(
      'KEYBOARD-UP connection=${tester.testTextInput.hasAnyClients} '
      'fieldPresent=${username.evaluate().length} '
      'sameElement='
      '${identical(tester.element(username), elementBefore)} '
      'body=${tester.getSize(find.byType(Scaffold)).height} '
      'scrollsAroundField='
      '${find.ancestor(of: username, matching: find.byType(SingleChildScrollView)).evaluate().length}',
    );

    expect(
      tester.testTextInput.hasAnyClients,
      isTrue,
      reason:
          'the keyboard arriving must not take away the ability to type: '
          'the field keeps its focus and its text must still arrive',
    );
    tester.testTextInput.enterText('typed after the keyboard');
    await tester.pump();
    expect(
      tester.widget<TextField>(username).controller?.text,
      'typed after the keyboard',
    );
  });
}
