// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for BCBugReportPage (REQ-MISC-007, FC #772 "URL too long when
// reporting bug"): there was previously no in-app bug-report composer at
// all, just a link straight out to GitHub's issue list. These tests lock
// down the two properties that actually matter for the requirement:
//   1. the description field never truncates arbitrarily long text, and
//   2. a report long enough to overflow a safe URL falls back to a full,
//      untruncated clipboard copy instead of silently cutting anything off.
//
// url_launcher and package_info_plus both hit real platform channels that
// don't exist in a `flutter test` sandbox, so both are swapped for fakes —
// UrlLauncherPlatform.instance (the package's own supported test seam) and
// PackageInfo.setMockInitialValues (package_info_plus's own test helper).
//
// Clipboard reads (`Clipboard.getData`) are avoided entirely: in this
// sandbox (no display server) the real engine's clipboard-read round trip
// never returns, hanging the test until the 10-minute default timeout. Only
// `Clipboard.setData` is exercised, and it's verified by mocking
// SystemChannels.platform directly and capturing the 'Clipboard.setData'
// call's arguments instead of reading them back.
import 'package:barechat/barechat/ui/bug_report_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

class _FakeUrlLauncher extends UrlLauncherPlatform {
  final List<String> canLaunchCalls = [];
  final List<String> launchCalls = [];
  bool canLaunchResult = true;

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> canLaunch(String url) async {
    canLaunchCalls.add(url);
    return canLaunchResult;
  }

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launchCalls.add(url);
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeUrlLauncher fakeLauncher;
  final clipboardWrites = <String>[];

  setUp(() {
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: '1.0.1',
      buildNumber: '1',
      buildSignature: '',
    );
    fakeLauncher = _FakeUrlLauncher();
    UrlLauncherPlatform.instance = fakeLauncher;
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

  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCBugReportPage(),
      ),
    );
    await tester.pumpAndSettle();
  }

  TextField _descriptionField(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField).at(1));

  // covers: REQ-MISC-007
  group('BCBugReportPage', () {
    testWidgets(
      'description field has no maxLength and never truncates long text',
      (tester) async {
        await pumpPage(tester);

        final field = _descriptionField(tester);
        // The one Flutter API that actually enforces truncation is
        // `maxLength` — asserting it's unset is the real guarantee "no
        // arbitrary length cap" is honored, not just an empirical string test.
        expect(field.maxLength, isNull);
        expect(
          field.maxLines,
          isNull,
        ); // null => unlimited lines, not capped to one.

        final longText =
            'Error: ${'x' * 5000}\nhttps://example.com/${'y' * 500}';
        await tester.enterText(find.byType(TextField).at(1), longText);
        await tester.pump();

        final controller = _descriptionField(tester).controller!;
        expect(controller.text.length, longText.length);
        expect(controller.text, longText);
      },
    );

    testWidgets(
      'Copy report puts the full title+description on the clipboard',
      (tester) async {
        await pumpPage(tester);

        await tester.enterText(find.byType(TextField).at(0), 'Crash on login');
        await tester.enterText(
          find.byType(TextField).at(1),
          'It crashes every time I tap login.',
        );
        await tester.pump();

        await tester.tap(find.widgetWithText(OutlinedButton, 'Copy report'));
        await tester.pump();

        expect(clipboardWrites, hasLength(1));
        final clip = clipboardWrites.single;
        expect(clip, contains('Crash on login'));
        expect(clip, contains('It crashes every time I tap login.'));
        expect(clip, contains('App version'));
        expect(clip, contains('Platform:'));
      },
    );

    testWidgets(
      'Open GitHub issue with empty description does not launch anything',
      (tester) async {
        await pumpPage(tester);

        await tester.tap(
          find.widgetWithText(FilledButton, 'Open GitHub issue'),
        );
        await tester.pump();

        expect(fakeLauncher.launchCalls, isEmpty);
        expect(find.text('Please describe the issue first'), findsOneWidget);
      },
    );

    testWidgets(
      'a short report opens a pre-filled GitHub issue URL with the text embedded',
      (tester) async {
        await pumpPage(tester);

        await tester.enterText(find.byType(TextField).at(0), 'Small bug');
        await tester.enterText(
          find.byType(TextField).at(1),
          'Short description of the problem.',
        );
        await tester.pump();

        await tester.tap(
          find.widgetWithText(FilledButton, 'Open GitHub issue'),
        );
        await tester.pumpAndSettle();

        expect(fakeLauncher.launchCalls, hasLength(1));
        final uri = Uri.parse(fakeLauncher.launchCalls.single);
        expect(uri.path, '/bzdOS/BareChat/issues/new');
        expect(uri.queryParameters['title'], 'Small bug');
        expect(
          uri.queryParameters['body'],
          contains('Short description of the problem.'),
        );
      },
    );

    testWidgets(
      'a very long report does not get truncated into the URL — it goes via clipboard instead',
      (tester) async {
        // A tall viewport so the long description below can't push the
        // "Open GitHub issue" button out of the range a scrollable actually
        // builds/lays out — that would be a test-harness artifact, not
        // anything about the app itself.
        tester.view.physicalSize = const Size(800, 4000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await pumpPage(tester);

        // Long enough that the pre-filled issue URL would exceed the page's
        // safe-URL-length threshold (the exact FC #772 complaint) — one long
        // wrapped line rather than many explicit newlines, so the field grows
        // wide-wrapped rather than absurdly tall.
        final longDescription = 'Stack trace: ${'frame at line X, ' * 200}';
        await tester.enterText(
          find.byType(TextField).at(0),
          'Long crash report',
        );
        await tester.enterText(find.byType(TextField).at(1), longDescription);
        await tester.pump();

        await tester.tap(
          find.widgetWithText(FilledButton, 'Open GitHub issue'),
        );
        await tester.pumpAndSettle();

        // Falls back to opening a *blank* issue (no giant query string)...
        expect(fakeLauncher.launchCalls, hasLength(1));
        final uri = Uri.parse(fakeLauncher.launchCalls.single);
        expect(uri.queryParameters, isEmpty);

        // ...but the full, untruncated text is on the clipboard for pasting.
        // (The page itself trims the description, so the trailing whitespace
        // this repeated-phrase generator leaves is expected to be gone too —
        // that's the app's own .trim(), not truncation.)
        expect(clipboardWrites, hasLength(1));
        final clip = clipboardWrites.single;
        expect(clip, contains(longDescription.trim()));
        expect(clip, isNot(contains('…')));
      },
    );
  });

  // REQ-PLAT-033 (tablet layout follow-up sweep): this full page (title
  // field, description field, Copy report/Open GitHub issue button row) had
  // no dedicated check at tablet-class widths, including a short-and-wide
  // landscape shape a real tablet in landscape often uses.
  // covers: REQ-PLAT-033
  group('REQ-PLAT-033: tablet-width layout', () {
    for (final size in const [Size(768, 1024), Size(1024, 600)]) {
      testWidgets(
        'renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await pumpPage(tester);

          expect(find.byType(BCBugReportPage), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
