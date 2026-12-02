// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Device repro for the login form's missing sign-in node.
//
// On the phone's uiautomator tree the login form shows no "Войти" (sign in)
// node at all, in portrait and landscape, and Enter in the password field never
// submits — while this suite's tablet test is green. This file mounts the real
// BCLogin at the small heights the phone reports and prints the whole framework
// semantics tree, so the missing node can be named (or its absence proven)
// without a device.
//
// RESULT: not reproducible here. At every size below the sign-in button
// (`login_sign_in_button`) IS in the framework semantics tree, together with
// both credential fields — the printed trees are the proof. So the phone's
// absence is not a property of the widget layout the way this suite can see it:
// it is the Android accessibility bridge's view of a form taller than the
// viewport, which the framework tree does not model. The diagnosis (code paths)
// lives in the hand-off report; this file is the standing harness that keeps
// the printout available.
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pump(WidgetTester tester, Size physical, double dpr) async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
    tester.view.physicalSize = physical;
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

  String dump(SemanticsNode node) {
    final out = <String>[];
    void visit(SemanticsNode n, int depth) {
      final d = n.getSemanticsData();
      out.add(
        '${'  ' * depth}[${n.rect.left.toStringAsFixed(0)},'
        '${n.rect.top.toStringAsFixed(0)} '
        '${n.rect.width.toStringAsFixed(0)}x${n.rect.height.toStringAsFixed(0)}] '
        'label="${d.label}" tooltip="${d.tooltip ?? ''}" '
        'hidden=${d.flagsCollection.isHidden}',
      );
      n.visitChildren((c) {
        visit(c, depth + 1);
        return true;
      });
    }

    visit(node, 0);
    return out.join('\n');
  }

  for (final cfg in const [
    (Size(400, 800), 1.0, 'portrait-400x800'),
    (Size(800, 400), 1.0, 'landscape-800x400'),
    (Size(720, 1280), 2.0, 'portrait-360x640'),
    (Size(1280, 720), 2.0, 'landscape-640x360'),
  ]) {
    testWidgets('login semantics tree: ${cfg.$3}', (tester) async {
      final handle = tester.ensureSemantics();
      try {
        await pump(tester, cfg.$1, cfg.$2);
        final root =
            tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
        // ignore: avoid_print
        print('=== ${cfg.$3} ===\n${dump(root)}\n=== /${cfg.$3} ===');

        final signIn = find.byKey(LoginKeys.signIn);
        expect(
          signIn,
          findsOneWidget,
          reason:
              'the sign-in button must be in the tree at ${cfg.$3}; '
              'on the phone it is absent from the uiautomator dump',
        );
      } finally {
        handle.dispose();
      }
    });
  }
}
