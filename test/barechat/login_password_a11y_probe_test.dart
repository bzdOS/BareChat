// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Login password-field accessibility probe (not a gate): dumps the
// accessibility tree of the login form and prints every node that is a text
// field, so "the password field is not addressable" can be attributed to a
// cause in code instead of being guessed at.
//
// The same form is probed at two view sizes - a phone (400x800 logical, the
// class of screen the UX audit was captured on) and 1280x800 - so a difference
// caused purely by the field being below the first screenful is visible as
// such. A tap probe runs at both, because a tap by coordinates is what the
// audit actually did.
//
// WHAT A RUN MEASURES (Flutter 3.44.8, `flutter test <this file>`, 4 green):
//
//  1. The password field IS built: three TextField widgets in the form
//     (homeserver / username / password, login.dart:1377/1654/1700) and three
//     separate isTextField nodes labelled "Homeserver", "Username",
//     "Password". So a two-step form that has not built the field yet does not
//     reproduce, and neither do the two names merging into one node.
//  2. The field is OFF-SCREEN on a phone. Field rects on a 400x800 viewport:
//     homeserver y=284..340, username y=934..990, password y=1022..1078 - the
//     password field's centre is 222 logical px below the bottom edge, so a tap
//     at those coordinates lands outside the render tree and the focus state is
//     unchanged before and after. That is the reported symptom.
//  3. The same taps at 400x1600 move focus, username first and then password:
//     the field, its FocusNode and its hit target all work. The form's length
//     is what puts the field out of reach, not the field.
//  4. Off-screen fields are flagged isHidden, and the flag is size dependent
//     (username+password hidden at 400x800 and 1280x800, not at 400x1600).
//     Hidden nodes are what a platform accessibility dump cannot see, which is
//     why a phone dump exposes a single EditText.
//  5. A screen-size-independent defect on the password field alone: it produces
//     exactly ONE node (the child's own node is excluded to keep the value out
//     of the tree), so that node is the only place focus can be reported - and
//     `focused` was a snapshot taken when the node was built. A tap on a device
//     changes the FocusNode without rebuilding the screen, so the flag went
//     stale the moment the field was touched. Fixed by rebuilding that wrapper
//     from the FocusNode's notifications; the red-then-green lock is 'password
//     field node mirrors focus into and out of the field' in
//     login_a11y_debt_test.dart. The value still never appears in the tree.
//
// After the fix the password node measures flags=[isTextField,isHidden,
// isFocusable] actions=[tap] at 400x800: reachable and activatable, value
// still empty. `isHidden` remains on a phone because the field sits 222px
// below the first screenful - NOT an accessibility-attribute defect, and not
// fixed here: it needs a decision about the shape of the form itself.
//
// Not measured here, so not claimed: TAB/DPAD traversal, the on-device
// uiautomator dump, and whether a real Android IME opens for this field.
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;

Size probeSize = const Size(1100, 2200);
double dpr = 2.75;

/// Flattens the semantics tree and returns every node, in tree order.
List<SemanticsNode> flatten(SemanticsNode node) {
  final out = <SemanticsNode>[node];
  node.visitChildren((SemanticsNode child) {
    out.addAll(flatten(child));
    return true;
  });
  return out;
}

// `SemanticsData.hasFlag` is deprecated in favour of `flagsCollection`, but
// `SemanticsFlags` exposes getters for only some of the flags printed here
// (isFocusable/hasEnabledState have no getter), so a probe that reports every
// flag it found has no non-deprecated spelling. The project's own gate is
// `flutter analyze lib/ --no-fatal-infos`, which does not cover test/.
String flagsOf(SemanticsData d) {
  final f = <String>[
    if (d.hasFlag(SemanticsFlag.isTextField)) 'isTextField',
    if (d.hasFlag(SemanticsFlag.isHidden)) 'isHidden',
    if (d.hasFlag(SemanticsFlag.isFocused)) 'isFocused',
    if (d.hasFlag(SemanticsFlag.isFocusable)) 'isFocusable',
    if (d.hasFlag(SemanticsFlag.hasEnabledState)) 'hasEnabledState',
    if (d.hasFlag(SemanticsFlag.isEnabled)) 'isEnabled',
    if (d.hasFlag(SemanticsFlag.isButton)) 'isButton',
  ];
  return f.join(',');
}

String actionsOf(SemanticsData d) {
  final a = <String>[
    if (d.hasAction(SemanticsAction.tap)) 'tap',
    if (d.hasAction(SemanticsAction.focus)) 'focus',
    if (d.hasAction(SemanticsAction.setText)) 'setText',
    if (d.hasAction(SemanticsAction.setSelection)) 'setSelection',
  ];
  return a.isEmpty ? '-' : a.join(',');
}

void printFields(WidgetTester tester, String tag) {
  final root = tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
  final all = flatten(root);
  // ignore: avoid_print
  print('=== BCLOGIN-A11Y-PROBE-BEGIN ($tag) ===');
  // ignore: avoid_print
  print(
    'view=${probeSize.width ~/ dpr}x${probeSize.height ~/ dpr} logical; '
    'TextField widgets in tree=${find.byType(TextField).evaluate().length}; '
    'semantics nodes=${all.length}',
  );
  final fields = all
      .where((n) => n.getSemanticsData().hasFlag(SemanticsFlag.isTextField))
      .toList();
  // ignore: avoid_print
  print('isTextField nodes: ${fields.length}');
  for (final n in fields) {
    final d = n.getSemanticsData();
    // ignore: avoid_print
    print(
      '  field id=${n.id} label="${d.label}" value="${d.value}" '
      'flags=[${flagsOf(d)}] actions=[${actionsOf(d)}]',
    );
  }
  // ignore: avoid_print
  print('--- actionable nodes without a label (NAF) ---');
  for (final n in all) {
    final d = n.getSemanticsData();
    if (d.label.isEmpty &&
        (d.hasAction(SemanticsAction.tap) ||
            d.hasAction(SemanticsAction.focus))) {
      // ignore: avoid_print
      print(
        '  NAF id=${n.id} flags=[${flagsOf(d)}] actions=[${actionsOf(d)}] '
        'value="${d.value}"',
      );
    }
  }
  // ignore: avoid_print
  print('=== BCLOGIN-A11Y-PROBE-END ($tag) ===');
}

Future<void> pumpLogin(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  await AppSettings.init(loadWebConfigFile: false);
  tester.view.physicalSize = probeSize;
  tester.view.devicePixelRatio = dpr;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCLogin(),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('PROBE phone-size: the password field is built and addressable', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpLogin(tester);
    printFields(tester, 'phone 400x800');

    // Is the password field reachable by its own semantics node, and does the
    // value stay out of the tree (REQ-SEC-PWD-001) at the same time?
    final pw = find.byKey(LoginKeys.password);
    // ignore: avoid_print
    print('password widget found: ${pw.evaluate().length}');
    await tester.enterText(pw, 'probe-secret');
    await tester.pumpAndSettle();
    final d = tester.getSemantics(pw).getSemanticsData();
    // ignore: avoid_print
    print(
      'after enterText into password: label="${d.label}" value="${d.value}" '
      'flags=[${flagsOf(d)}] actions=[${actionsOf(d)}] '
      '(value must stay empty: it is hidden by design)',
    );
    handle.dispose();
  });

  testWidgets('PROBE desktop-size: same form at the size the repo locks use', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    probeSize = const Size(1280, 800);
    dpr = 1.0;
    await pumpLogin(tester);
    printFields(tester, 'desktop 1280x800');
    handle.dispose();
  });

  // Unambiguous focus measurement: EditableText owns the FocusNode, so ask
  // the widget tree directly. (FocusManager.primaryFocus.debugLabel is EMPTY
  // for EditableText, so it cannot tell "no focus" from "focus, unnamed".)
  Future<Map<String, bool>> focusState(WidgetTester tester) async {
    final out = <String, bool>{};
    for (final e in find.byType(EditableText).evaluate()) {
      final w = e.widget as EditableText;
      out['${w.obscureText ? "obscured" : "plain"}:field${out.length}'] =
          w.focusNode.hasFocus;
    }
    return out;
  }

  for (final size in [const Size(400, 800), const Size(400, 1600)]) {
    testWidgets(
      'PROBE tap ${size.width}x${size.height}: does a tap move focus',
      (tester) async {
        probeSize = size;
        dpr = 1.0;
        await pumpLogin(tester);
        // ignore: avoid_print
        print('--- tap probe at ${size.width}x${size.height} ---');
        for (final key in const [
          'login_homeserver_field',
          'login_username_field',
          'login_password_field',
        ]) {
          final f = find.byKey(ValueKey(key));
          final rect = tester.getRect(f);
          final inView = rect.top >= 0 && rect.bottom <= size.height;
          // ignore: avoid_print
          print(
            '$key rect=$rect onScreen=$inView focusBefore='
            '${await focusState(tester)}',
          );
          await tester.tapAt(rect.center);
          await tester.pumpAndSettle();
          // ignore: avoid_print
          print('   after tapAt -> focus=${await focusState(tester)}');
        }
      },
    );
  }
}
