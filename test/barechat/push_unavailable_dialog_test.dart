// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Triggers the same dismissal-before-show contract used when UnifiedPush is
/// unavailable: set flag, then show dialog only if still mounted.
Future<void> triggerPushUnavailable(
  BuildContext context,
  AppState app, {
  required bool mountedNow,
}) async {
  if (app.pushUnavailableDialogDismissed) return;
  await app.setPushUnavailableDialogDismissed(true);
  if (!mountedNow) return;
  BCChatListController.showPushUnavailableDialog(context);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'push unavailable: flag set before dialog is shown',
    (tester) async {
      final app = AppState();
      expect(app.pushUnavailableDialogDismissed, isFalse);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () =>
                    triggerPushUnavailable(context, app, mountedNow: true),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }

      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(app.pushUnavailableDialogDismissed, isTrue);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        await SharedPreferences.getInstance().then(
          (p) => p.getBool('push_unavailable_dialog_dismissed'),
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'push unavailable: dismissed flag prevents showing dialog again',
    (tester) async {
      final app = AppState();
      await app.setPushUnavailableDialogDismissed(true);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () =>
                    triggerPushUnavailable(context, app, mountedNow: true),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }

      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  testWidgets(
    'push unavailable: !mounted path sets flag but shows no dialog',
    (tester) async {
      final app = AppState();

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));

      await triggerPushUnavailable(
        tester.element(find.byType(SizedBox)),
        app,
        mountedNow: false,
      );
      await tester.pump();

      expect(app.pushUnavailableDialogDismissed, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );
}
