// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Tests for maskSecret/showRevealableSecretDialog (REQ-MISC-009): BareChat's
// getAccessToken() FFI call existed but was never exposed to the user — this
// exercises the reveal/copy dialog BCDevicesPage now uses to surface it.
// Driven with a plain string secret rather than a real BareChatBackend
// (which needs a live logged-in session a widget-test sandbox doesn't have)
// since the dialog itself doesn't know or care where the secret came from.
//
// The copy button is verified by mocking SystemChannels.platform and
// capturing the 'Clipboard.setData' call directly, not by reading the
// clipboard back with Clipboard.getData — in this sandbox (no display
// server) that read never returns, hanging the test until its timeout.
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final clipboardWrites = <String>[];

  setUp(() {
    clipboardWrites.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboardWrites.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  // covers: REQ-MISC-009
  group('maskSecret', () {
    test('keeps a short prefix and suffix, bullets out the middle', () {
      final masked = maskSecret('syt_abcdefghijklmnopqrstuvwxyz_1234');
      expect(masked, startsWith('syt_ab'));
      expect(masked, endsWith('1234'));
      expect(masked, contains('•'));
      expect(masked, isNot(contains('cdefghijklmnop')));
      expect(masked.length, 'syt_abcdefghijklmnopqrstuvwxyz_1234'.length);
    });

    test('fully bullets out a secret too short to safely partially reveal', () {
      final masked = maskSecret('short1');
      expect(masked, '•' * 'short1'.length);
    });
  });

  // covers: REQ-MISC-009
  group('showRevealableSecretDialog', () {
    const secret = 'syt_verysecrettoken_1234567890abcdef';

    Future<void> pump(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          // showRevealableSecretDialog's button labels go through L10n.of(ctx);
          // without the app's localizations delegate in scope every action
          // throws "Null check operator used on a null value" while building.
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => showRevealableSecretDialog(
                  context,
                  title: 'Your access token',
                  secret: secret,
                  warning: 'Treat this like a password.',
                  copiedMessage: 'Access token copied',
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      // The L10n delegate loads its locale through a deferred loadLibrary(),
      // so the first frame after pumpWidget renders an empty Localizations
      // scope; settle before looking for the button.
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('opens masked by default, not showing the raw secret', (
      tester,
    ) async {
      await pump(tester);

      expect(find.text('Your access token'), findsOneWidget);
      expect(find.text('Treat this like a password.'), findsOneWidget);
      expect(find.text(secret), findsNothing);
      expect(find.text(maskSecret(secret)), findsOneWidget);
    });

    testWidgets('Reveal shows the full secret, Hide masks it again', (
      tester,
    ) async {
      await pump(tester);

      await tester.tap(find.widgetWithText(TextButton, 'Reveal'));
      await tester.pump();
      expect(find.text(secret), findsOneWidget);
      expect(find.text(maskSecret(secret)), findsNothing);

      await tester.tap(find.widgetWithText(TextButton, 'Hide'));
      await tester.pump();
      expect(find.text(secret), findsNothing);
      expect(find.text(maskSecret(secret)), findsOneWidget);
    });

    testWidgets(
      'Copy puts the full, unmasked secret on the clipboard and closes the dialog',
      (tester) async {
        await pump(tester);

        await tester.tap(find.widgetWithText(TextButton, 'Copy'));
        await tester.pumpAndSettle();

        expect(clipboardWrites, [secret]);
        expect(find.text('Your access token'), findsNothing); // dialog closed
        expect(find.text('Access token copied'), findsOneWidget); // snackbar
      },
    );

    testWidgets('Close dismisses without copying anything', (tester) async {
      await pump(tester);

      await tester.tap(find.widgetWithText(TextButton, 'Close'));
      await tester.pumpAndSettle();

      expect(find.text('Your access token'), findsNothing);
    });
  });
}
