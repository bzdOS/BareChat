// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MISC-008 (FC #1953, "[BUG]: Error Widget"): there was previously no
// app-wide safety net for an uncaught exception during widget build — no
// `ErrorWidget.builder` override at all, so any such exception fell
// through to Flutter's bare default fallback (a jarring red box in debug,
// an unhelpful gray "Error" box in release). This drives a real build
// exception through the widget tree and asserts the CUSTOM fallback from
// `installGlobalErrorHandling()` (lib/main.dart) is what actually renders
// in its place, not the framework default.
import 'package:barechat/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // installGlobalErrorHandling() mutates the global, static
  // ErrorWidget.builder — flutter_test's TestWidgetsFlutterBinding actively
  // asserts, at the end of EACH test's body (before tearDown callbacks even
  // run — a plain `tearDown(() => ErrorWidget.builder = ...)` is too late
  // and fails that assertion), that no test leaves it changed. So each test
  // below restores it itself as its very last step, rather than via
  // tearDown. (Deliberately does NOT touch FlutterError.onError — see
  // installGlobalErrorHandling's own doc comment on why an earlier version
  // of this fix that did broke flutter_test's own exception-tracking for
  // every test in the suite.)
  final defaultErrorWidgetBuilder = ErrorWidget.builder;

  // covers: REQ-MISC-008
  testWidgets(
    'a widget that throws during build renders the friendly fallback, not the default error box',
    (tester) async {
      installGlobalErrorHandling();

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              throw Exception('deliberate test build failure');
            },
          ),
        ),
      );
      // The framework reports the build exception (via FlutterError.onError
      // — flutter_test's own handler, untouched by this fix) and swaps in
      // ErrorWidget.builder's result for the failed subtree instead of
      // crashing/leaving a blank screen — the test harness still tracks it
      // as a "reported error" that must be drained via takeException(),
      // same convention message_bubble_test.dart uses for its own
      // pre-existing, expected overflow exception.
      final reported = tester.takeException();
      expect(reported, isA<Exception>());

      expect(
        find.text('Something went wrong displaying this.'),
        findsOneWidget,
        reason:
            'the custom ErrorWidget.builder fallback should be showing, '
            'not Flutter\'s bare default error box',
      );
      // Flutter's own default ErrorWidget renders literal "Error" text —
      // confirm that's NOT what's on screen (i.e. this isn't accidentally
      // passing because the default happens to satisfy some other check).
      expect(find.text('Error'), findsNothing);

      ErrorWidget.builder = defaultErrorWidgetBuilder;
    },
  );

  // covers: REQ-MISC-008
  testWidgets(
    'a normal, non-throwing widget tree is completely unaffected',
    (tester) async {
      installGlobalErrorHandling();

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('all good'))),
      );

      expect(find.text('all good'), findsOneWidget);
      expect(find.text('Something went wrong displaying this.'), findsNothing);
      expect(tester.takeException(), isNull);

      ErrorWidget.builder = defaultErrorWidgetBuilder;
    },
  );
}
