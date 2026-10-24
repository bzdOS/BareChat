// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// REQ-FIND-007: GIF search UI. The Tenor HTTP layer is mocked — live
// provider connectivity with a real API key was NOT verified as part of
// this change; see HANDOFF/audit notes. Note: this sheet's search field
// uses autofocus, so tests deliberately avoid tester.pumpAndSettle() (a
// blinking cursor's Timer.periodic can make it hang) in favor of bounded
// tester.pump() calls — same reasoning as recent_files_picker_test.dart's
// notes on testWidgets' fake-clock zone.
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/domain/tenor_gif_service.dart';
import 'package:barechat/barechat/ui/widgets/gif_search_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  Future<Object?> openSheet(
    WidgetTester tester,
    BuildContext context,
    TenorGifService service,
  ) {
    return showModalBottomSheet<Object?>(
      context: context,
      builder: (_) => BCGifSearchSheet(service: service),
    );
  }

  Widget harness(void Function(BuildContext) captureContext) => MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) {
          captureContext(context);
          return const SizedBox();
        },
      ),
    ),
  );

  testWidgets(
    'with no api key configured, shows an unavailable message and a fallback',
    (tester) async {
      BuildContext? ctx;
      await tester.pumpWidget(harness((c) => ctx = c));
      await tester.pump();

      final service = TenorGifService(apiKey: '');
      final future = openSheet(tester, ctx!, service);
      await tester.pump();
      await tester.pump(
        const Duration(milliseconds: 400),
      ); // sheet open animation

      expect(find.textContaining('GIF search is unavailable'), findsOneWidget);
      expect(find.text('Pick a .gif file instead'), findsWidgets);

      await tester.tap(find.text('Pick a .gif file instead').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final result = await future;
      expect(identical(result, kBrowseGifFileRequested), isTrue);
    },
  );

  // covers: REQ-FIND-007
  testWidgets('typing a keyword shows matching GIFs after the debounce', (
    tester,
  ) async {
    final client = MockClient((request) async {
      expect(request.url.queryParameters['q'], 'laugh');
      return http.Response(
        jsonEncode({
          'results': [
            {
              'id': 'g1',
              'content_description': 'laughing',
              'media_formats': {
                'gif': {'url': 'https://tenor.example/g1.gif'},
                'tinygif': {'url': 'https://tenor.example/g1-tiny.gif'},
              },
            },
          ],
        }),
        200,
      );
    });
    final service = TenorGifService(client: client, apiKey: 'test-key');

    BuildContext? ctx;
    await tester.pumpWidget(harness((c) => ctx = c));
    await tester.pump();
    unawaited(openSheet(tester, ctx!, service));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Type a keyword to search for GIFs'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'laugh');
    await tester.pump(); // reflect the typed text
    // Debounce is 400ms — advance past it (fake-clock Timer, so this must
    // be a tester.pump(duration), not a real Future.delayed).
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump(); // let the search Future's result settle

    expect(find.byType(GridView), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('tapping a result returns the selected TenorGif', (tester) async {
    final client = MockClient(
      (request) async => http.Response(
        jsonEncode({
          'results': [
            {
              'id': 'g1',
              'content_description': 'laughing',
              'media_formats': {
                'gif': {'url': 'https://tenor.example/g1.gif'},
                'tinygif': {'url': 'https://tenor.example/g1-tiny.gif'},
              },
            },
          ],
        }),
        200,
      ),
    );
    final service = TenorGifService(client: client, apiKey: 'test-key');

    BuildContext? ctx;
    await tester.pumpWidget(harness((c) => ctx = c));
    await tester.pump();
    final future = openSheet(tester, ctx!, service);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.enterText(find.byType(TextField), 'laugh');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();

    await tester.tap(find.byType(Image).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final result = await future;
    expect(result, isA<TenorGif>());
    expect((result as TenorGif).id, 'g1');
  });

  testWidgets('a provider error is shown inline, not as a crash', (
    tester,
  ) async {
    final client = MockClient((request) async => http.Response('boom', 500));
    final service = TenorGifService(client: client, apiKey: 'test-key');

    BuildContext? ctx;
    await tester.pumpWidget(harness((c) => ctx = c));
    await tester.pump();
    unawaited(openSheet(tester, ctx!, service));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.enterText(find.byType(TextField), 'laugh');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();

    expect(find.textContaining('GIF search failed'), findsOneWidget);
  });

  // REQ-THEME-019 (issue #3120): part of the broader "operable by keyboard
  // alone, with real screen-reader labels" sweep — a prior static-code audit
  // pass flagged this grid's result tiles as "an exact repeat of the
  // original swatch bug" (bare GestureDetector, no keyboard focus path, no
  // Semantics label for what a sighted user sees as an image preview).
  // Fixed the same way theme_settings.dart's swatches were: Material +
  // InkWell (focusable, Enter/Space-activatable by default) plus an outer
  // Semantics(button: true, label: 'GIF: <description>').
  testWidgets('a GIF result tile is reachable via Tab, exposes a screen-reader '
      'label, and is activatable via Enter', (tester) async {
    final client = MockClient(
      (request) async => http.Response(
        jsonEncode({
          'results': [
            {
              'id': 'g1',
              'content_description': 'laughing',
              'media_formats': {
                'gif': {'url': 'https://tenor.example/g1.gif'},
                'tinygif': {'url': 'https://tenor.example/g1-tiny.gif'},
              },
            },
          ],
        }),
        200,
      ),
    );
    final service = TenorGifService(client: client, apiKey: 'test-key');

    BuildContext? ctx;
    await tester.pumpWidget(harness((c) => ctx = c));
    await tester.pump();
    final future = openSheet(tester, ctx!, service);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.enterText(find.byType(TextField), 'laugh');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();

    final tile = find.bySemanticsLabel('GIF: laughing');
    expect(
      tile,
      findsOneWidget,
      reason: 'the result tile must carry a descriptive screen-reader label',
    );

    bool primaryFocusIsWithin(Finder subtreeRoot) {
      final primaryContext = FocusManager.instance.primaryFocus?.context;
      if (primaryContext == null) return false;
      return find
          .descendant(
            of: subtreeRoot,
            matching: find.byElementPredicate((e) => e == primaryContext),
          )
          .evaluate()
          .isNotEmpty;
    }

    var reached = false;
    for (var i = 0; i < 20; i++) {
      if (primaryFocusIsWithin(tile)) {
        reached = true;
        break;
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(
      reached,
      isTrue,
      reason:
          'keyboard Tab traversal must be able to reach the GIF result '
          'tile — a GestureDetector-based tile would never accept focus, so '
          'this would fail before the fix',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final result = await future;
    expect(result, isA<TenorGif>());
    expect((result as TenorGif).id, 'g1');
  });

  // REQ-PLAT-033 (tablet layout follow-up sweep): the result GridView had no
  // dedicated check at tablet-class widths — including a short-and-wide
  // landscape shape a real tablet in landscape often uses, which is the more
  // likely place for a fixed-height sheet/grid to clip.
  // covers: REQ-PLAT-033
  group('REQ-PLAT-033: tablet-width layout', () {
    for (final size in const [Size(768, 1024), Size(1024, 600)]) {
      testWidgets(
        'the results grid renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final client = MockClient(
            (request) async => http.Response(
              jsonEncode({
                'results': [
                  for (var i = 0; i < 6; i++)
                    {
                      'id': 'g$i',
                      'content_description':
                          'A genuinely long GIF description number $i that keeps going',
                      'media_formats': {
                        'gif': {'url': 'https://tenor.example/g$i.gif'},
                        'tinygif': {
                          'url': 'https://tenor.example/g$i-tiny.gif',
                        },
                      },
                    },
                ],
              }),
              200,
            ),
          );
          final service = TenorGifService(client: client, apiKey: 'test-key');

          BuildContext? ctx;
          await tester.pumpWidget(harness((c) => ctx = c));
          await tester.pump();
          unawaited(openSheet(tester, ctx!, service));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));

          await tester.enterText(find.byType(TextField), 'laugh');
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 450));
          await tester.pump();

          expect(find.byType(GridView), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
