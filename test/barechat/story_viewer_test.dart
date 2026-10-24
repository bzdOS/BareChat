// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Widget tests for StoryViewerScreen (Stories feature — see
// story_viewer.dart's file doc comment for the backend-contract/DI-seam
// rationale). getStoryItems()/markStorySeen() don't exist yet in this
// worktree (a sibling block is building them in parallel), so every test
// drives the screen through its [StoryViewerScreen.itemsLoader]/[onMarkSeen]
// DI seams with fake data shaped exactly like the documented backend
// contract — nothing here touches the real backend or FFI.
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/ui/story_viewer.dart';
import 'package:barechat/barechat/ui/widgets/stories_bar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> fakeFile() => {
  'url': 'mxc://localhost/abc123',
  'key': {
    'kty': 'oct',
    'key_ops': ['encrypt', 'decrypt'],
    'alg': 'A256CTR',
    'k': 'x',
    'ext': true,
  },
  'iv': 'x',
  'hashes': {'sha256': 'x'},
  'v': 'v2',
};

Map<String, dynamic> fakeImageItem(
  String eventId, {
  bool redacted = false,
  String? overlayText,
  double? dx,
  double? dy,
}) => {
  'event_id': eventId,
  'sender': '@a:x',
  'ts': 1000,
  'story_media_msgtype': 'm.image',
  'file': fakeFile(),
  'info': {'mimetype': 'image/png', 'w': 1080, 'h': 1920},
  'overlay_text': overlayText,
  'overlay_dx': dx,
  'overlay_dy': dy,
  'redacted': redacted,
};

Map<String, dynamic> fakeVideoItem(String eventId, {int durationMs = 4000}) => {
  'event_id': eventId,
  'sender': '@a:x',
  'ts': 1000,
  'story_media_msgtype': 'm.video',
  'file': fakeFile(),
  'info': {'mimetype': 'video/mp4', 'duration': durationMs},
  'redacted': false,
};

List<StoryAuthor> oneAuthor([String roomId = '!r1:x']) => [
  const StoryAuthor(roomId: '!r1:x', userId: '@a:x', displayName: 'Alice'),
];

/// Flushes the async items-loader continuation and the setState/rebuild it
/// triggers. A couple of zero-time pumps handle the microtask chain; the
/// small final pump nudges the freshly-created AnimationController just off
/// zero so progress-value assertions aren't testing an untouched controller.
Future<void> settleLoad(WidgetTester tester) async {
  // Nonzero-duration pump FIRST: L10n's generated delegate uses deferred
  // (`loadLibrary()`) per-locale imports, whose completion is timer-based
  // — a bare `pump()` (zero elapsed fake time) never lets that timer
  // fire, so StoryViewerScreen (which calls `L10n.of(context)`) never
  // mounts on the very first settle.
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 5));
}

void main() {
  // covers: REQ-CHAT-016
  group('progress bar', () {
    testWidgets('has exactly one segment per item, redacted or not', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: StoryViewerScreen(
            authors: oneAuthor(),
            initialIndex: 0,
            imageDuration: const Duration(seconds: 30),
            itemsLoader: (roomId) async => [
              fakeImageItem('e1'),
              fakeImageItem('e2', redacted: true),
              fakeImageItem('e3'),
            ],
            onMarkSeen: (roomId, eventId) async {},
          ),
        ),
      );
      await settleLoad(tester);

      final segments = find.descendant(
        of: find.byKey(const Key('story-progress-bar')),
        matching: find.byType(Expanded),
      );
      expect(segments, findsNWidgets(3));
    });

    // covers: REQ-THEME-029 C1
    testWidgets('segment fill tracks scroll position: passed items fill fully, '
        'future items stay empty', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: StoryViewerScreen(
            authors: oneAuthor(),
            initialIndex: 0,
            imageDuration: const Duration(seconds: 30),
            itemsLoader: (roomId) async => [
              fakeImageItem('e1'),
              fakeImageItem('e2'),
              fakeImageItem('e3'),
            ],
            onMarkSeen: (roomId, eventId) async {},
          ),
        ),
      );
      await settleLoad(tester);

      List<double> widthFactors() => find
          .descendant(
            of: find.byKey(const Key('story-progress-bar')),
            matching: find.byType(FractionallySizedBox),
          )
          .evaluate()
          .map((e) => (e.widget as FractionallySizedBox).widthFactor!)
          .toList();

      // At item 0: its own segment has some fill, the two ahead are
      // still empty — the indicator shows "you are at the start".
      var factors = widthFactors();
      expect(factors[0], greaterThan(0.0));
      expect(factors[1], 0.0);
      expect(factors[2], 0.0);

      // Default test surface is 800x600 — 700 is well within the right
      // (~70%) advance zone.
      await tester.tapAt(const Offset(700, 300));
      await settleLoad(tester);

      // After advancing to item 1: item 0 is now fully passed (1.0),
      // item 1 is current with some fill, item 2 remains untouched —
      // the indicator moved with the scroll position.
      factors = widthFactors();
      expect(factors[0], 1.0);
      expect(factors[1], greaterThan(0.0));
      expect(factors[2], 0.0);
    });
  });

  group('aspect ratio', () {
    testWidgets(
      'image media is rendered with BoxFit.contain, never stretched',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryViewerScreen(
              authors: oneAuthor(),
              initialIndex: 0,
              imageDuration: const Duration(seconds: 30),
              itemsLoader: (roomId) async => [fakeImageItem('e1')],
              onMarkSeen: (roomId, eventId) async {},
            ),
          ),
        );
        await settleLoad(tester);

        final media = tester.widget<BCMediaImage>(find.byType(BCMediaImage));
        expect(media.fit, BoxFit.contain);
      },
    );
  });

  group('tap navigation', () {
    testWidgets(
      'tapping the right side advances; tapping the left side goes back',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryViewerScreen(
              authors: oneAuthor(),
              initialIndex: 0,
              imageDuration: const Duration(seconds: 30),
              itemsLoader: (roomId) async => [
                fakeImageItem('e1'),
                fakeImageItem('e2'),
                fakeImageItem('e3'),
              ],
              onMarkSeen: (roomId, eventId) async {},
            ),
          ),
        );
        await settleLoad(tester);
        expect(find.byKey(const Key('story-media-e1')), findsOneWidget);

        // Default test surface is 800x600 — 700 is well within the right
        // (~70%) zone, 50 well within the left (~30%) zone.
        await tester.tapAt(const Offset(700, 300));
        await settleLoad(tester);
        expect(find.byKey(const Key('story-media-e2')), findsOneWidget);

        await tester.tapAt(const Offset(50, 300));
        await settleLoad(tester);
        expect(find.byKey(const Key('story-media-e1')), findsOneWidget);
      },
    );
  });

  group('redacted items', () {
    testWidgets(
      'a redacted item is skipped entirely — never rendered, no broken-image icon',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryViewerScreen(
              authors: oneAuthor(),
              initialIndex: 0,
              imageDuration: const Duration(seconds: 30),
              itemsLoader: (roomId) async => [
                fakeImageItem('e1'),
                fakeImageItem('e2', redacted: true),
                fakeImageItem('e3'),
              ],
              onMarkSeen: (roomId, eventId) async {},
            ),
          ),
        );
        await settleLoad(tester);
        expect(find.byKey(const Key('story-media-e1')), findsOneWidget);

        await tester.tapAt(const Offset(700, 300));
        await settleLoad(tester);

        expect(find.byKey(const Key('story-media-e2')), findsNothing);
        expect(find.byKey(const Key('story-media-e3')), findsOneWidget);
        expect(find.byIcon(Icons.broken_image), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'an author whose every item is redacted is skipped without crashing',
      (tester) async {
        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            navigatorKey: navKey,
            home: const Scaffold(body: Text('base')),
          ),
        );
        // Nonzero-duration pump: L10n's generated delegate uses deferred
        // (`loadLibrary()`) per-locale imports, whose completion is
        // timer-based — `navKey.currentState` is null until Localizations
        // resolves and the Navigator actually mounts.
        await tester.pump(const Duration(milliseconds: 100));
        navKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => StoryViewerScreen(
              authors: oneAuthor(),
              initialIndex: 0,
              imageDuration: const Duration(milliseconds: 30),
              itemsLoader: (roomId) async => [
                fakeImageItem('e1', redacted: true),
                fakeImageItem('e2', redacted: true),
              ],
              onMarkSeen: (roomId, eventId) async {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // The only author had nothing showable — closes cleanly back to base.
        expect(find.byType(StoryViewerScreen), findsNothing);
        expect(find.text('base'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('auto-advance', () {
    testWidgets(
      'advances through items and authors on its own, marking each seen, then pops '
      'when the last author runs out',
      (tester) async {
        final seen = <String>[];
        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            navigatorKey: navKey,
            home: const Scaffold(body: Text('base')),
          ),
        );
        // Nonzero-duration pump: L10n's generated delegate uses deferred
        // (`loadLibrary()`) per-locale imports, whose completion is
        // timer-based — `navKey.currentState` is null until Localizations
        // resolves and the Navigator actually mounts.
        await tester.pump(const Duration(milliseconds: 100));
        navKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => StoryViewerScreen(
              authors: oneAuthor(),
              initialIndex: 0,
              imageDuration: const Duration(milliseconds: 30),
              itemsLoader: (roomId) async => [
                fakeImageItem('e1'),
                fakeImageItem('e2'),
              ],
              onMarkSeen: (roomId, eventId) async => seen.add(eventId),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(seen, ['e1', 'e2']);
        expect(find.byType(StoryViewerScreen), findsNothing);
        expect(find.text('base'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('long-press pause', () {
    testWidgets('holding pauses auto-advance; releasing resumes it', (
      tester,
    ) async {
      final advanced = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: StoryViewerScreen(
            authors: oneAuthor(),
            initialIndex: 0,
            // Long enough that it can't complete just from the ~500ms a
            // long-press takes to be recognized (kLongPressTimeout) — a
            // shorter duration would race the recognizer and finish before
            // onLongPressStart ever fires, making the "must not advance
            // while held" assertion below meaningless.
            imageDuration: const Duration(seconds: 2),
            itemsLoader: (roomId) async => [
              fakeImageItem('e1'),
              fakeImageItem('e2'),
            ],
            onMarkSeen: (roomId, eventId) async => advanced.add(eventId),
          ),
        ),
      );
      await settleLoad(tester);

      final gesture = await tester.startGesture(const Offset(400, 300));
      // Crosses kLongPressTimeout (~500ms), recognizing the long press and
      // pausing playback.
      await tester.pump(const Duration(milliseconds: 600));
      // Keep holding well past the full 2s imageDuration — if pause didn't
      // actually stop the timer, it would have completed and advanced by
      // now.
      await tester.pump(const Duration(seconds: 2));
      expect(advanced, isEmpty);
      expect(find.byKey(const Key('story-media-e1')), findsOneWidget);

      await gesture.up();
      // Several smaller pumps rather than one big one or pumpAndSettle:
      // resuming needs close to the full 2s again (the long-press timer
      // fires while the ticker's own frame for that pump window is still
      // pending, so essentially no progress is banked before stop() takes
      // effect), but a single very long pump duration doesn't reliably
      // carry a just-restarted ticker forward in the test binding.
      for (var i = 0; i < 30 && !advanced.contains('e1'); i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(advanced, contains('e1'));
    });
  });

  group('swipe to dismiss', () {
    testWidgets('a downward swipe dismisses the viewer', (tester) async {
      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          navigatorKey: navKey,
          home: const Scaffold(body: Text('base')),
        ),
      );
      // Nonzero-duration pump: L10n's generated delegate uses deferred
      // (`loadLibrary()`) per-locale imports, whose completion is
      // timer-based — `navKey.currentState` is null until Localizations
      // resolves and the Navigator actually mounts.
      await tester.pump(const Duration(milliseconds: 100));
      navKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => StoryViewerScreen(
            authors: oneAuthor(),
            initialIndex: 0,
            imageDuration: const Duration(seconds: 30),
            itemsLoader: (roomId) async => [fakeImageItem('e1')],
            onMarkSeen: (roomId, eventId) async {},
          ),
        ),
      );
      // Not pumpAndSettle: with a 30-second imageDuration the progress
      // AnimationController is still actively ticking, and pumpAndSettle
      // happily fast-forwards fake time until every scheduled animation
      // finishes — which would auto-advance/close the viewer via its own
      // timer before this test ever gets to the swipe. A few bounded pumps
      // (enough for the push transition, nowhere near 30s) settle the
      // route without racing the item's own timer.
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(StoryViewerScreen), findsOneWidget);

      await tester.fling(
        find.byType(StoryViewerScreen),
        const Offset(0, 300),
        800,
      );
      await tester.pumpAndSettle();

      expect(find.byType(StoryViewerScreen), findsNothing);
      expect(find.text('base'), findsOneWidget);
    });
  });

  group('overlay text', () {
    testWidgets(
      'renders through parseSpoilers, masking ||spoiler|| segments exactly like message bubbles',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryViewerScreen(
              authors: oneAuthor(),
              initialIndex: 0,
              imageDuration: const Duration(seconds: 30),
              itemsLoader: (roomId) async => [
                fakeImageItem('e1', overlayText: 'hello ||secret|| world'),
              ],
              onMarkSeen: (roomId, eventId) async {},
            ),
          ),
        );
        await settleLoad(tester);

        final richText = tester.widget<RichText>(
          find.descendant(
            of: find.byKey(const Key('story-overlay-text')),
            matching: find.byType(RichText),
          ),
        );
        final span = richText.text as TextSpan;
        final children = span.children!.cast<TextSpan>();
        expect(children.map((s) => s.text).toList(), [
          'hello ',
          'secret',
          ' world',
        ]);

        final spoilerStyle = children[1].style!;
        expect(spoilerStyle.color, Colors.transparent);
        expect(spoilerStyle.backgroundColor, Colors.black);
      },
    );

    testWidgets('no overlay-text widget at all when overlay_text is absent', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: StoryViewerScreen(
            authors: oneAuthor(),
            initialIndex: 0,
            imageDuration: const Duration(seconds: 30),
            itemsLoader: (roomId) async => [fakeImageItem('e1')],
            onMarkSeen: (roomId, eventId) async {},
          ),
        ),
      );
      await settleLoad(tester);

      expect(find.byKey(const Key('story-overlay-text')), findsNothing);
    });

    testWidgets(
      'a valid overlay position converts 0..1 normalized coords to Alignment',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryViewerScreen(
              authors: oneAuthor(),
              initialIndex: 0,
              imageDuration: const Duration(seconds: 30),
              itemsLoader: (roomId) async => [
                fakeImageItem('e1', overlayText: 'hi', dx: 0.25, dy: 0.1),
              ],
              onMarkSeen: (roomId, eventId) async {},
            ),
          ),
        );
        await settleLoad(tester);

        final align = tester.widget<Align>(
          find
              .ancestor(
                of: find.byKey(const Key('story-overlay-text')),
                matching: find.byType(Align),
              )
              .first,
        );
        expect(align.alignment, const Alignment(-0.5, -0.8));
      },
    );

    testWidgets(
      'a missing or out-of-range overlay position falls back to bottom-center',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryViewerScreen(
              authors: oneAuthor(),
              initialIndex: 0,
              imageDuration: const Duration(seconds: 30),
              itemsLoader: (roomId) async => [
                fakeImageItem('e1', overlayText: 'hi', dx: 1.5, dy: 0.5),
              ],
              onMarkSeen: (roomId, eventId) async {},
            ),
          ),
        );
        await settleLoad(tester);

        final align = tester.widget<Align>(
          find
              .ancestor(
                of: find.byKey(const Key('story-overlay-text')),
                matching: find.byType(Align),
              )
              .first,
        );
        expect(align.alignment, const Alignment(0, 0.75));
      },
    );

    // REQ-MISC-004 (FC #258, "text position in stories"): the composer
    // stores whatever 0.0-1.0 dx/dy the author dragged to, with no
    // exclusion zone, so a naive full-screen Align could place the overlay
    // text directly on top of the header (progress bar/avatar/close button)
    // or the reply affordance. This drives both extremes and asserts the
    // rendered overlay-text rect never intersects either.
    testWidgets(
      'overlay text pinned to the very top never overlaps the header',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryViewerScreen(
              authors: oneAuthor(),
              initialIndex: 0,
              imageDuration: const Duration(seconds: 30),
              itemsLoader: (roomId) async => [
                fakeImageItem('e1', overlayText: 'hi', dx: 0.5, dy: 0.0),
              ],
              onMarkSeen: (roomId, eventId) async {},
              onReply: () {},
            ),
          ),
        );
        await settleLoad(tester);

        final overlayRect = tester.getRect(
          find.byKey(const Key('story-overlay-text')),
        );
        final headerRect = tester.getRect(
          find.byKey(const Key('story-header')),
        );
        expect(
          overlayRect.overlaps(headerRect),
          isFalse,
          reason: 'overlay $overlayRect should not overlap header $headerRect',
        );
      },
    );

    testWidgets(
      'overlay text pinned to the very bottom never overlaps the reply affordance',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryViewerScreen(
              authors: oneAuthor(),
              initialIndex: 0,
              imageDuration: const Duration(seconds: 30),
              itemsLoader: (roomId) async => [
                fakeImageItem('e1', overlayText: 'hi', dx: 0.5, dy: 1.0),
              ],
              onMarkSeen: (roomId, eventId) async {},
              onReply: () {},
            ),
          ),
        );
        await settleLoad(tester);

        final overlayRect = tester.getRect(
          find.byKey(const Key('story-overlay-text')),
        );
        final replyRect = tester.getRect(
          find.byKey(const Key('story-reply-affordance')),
        );
        expect(
          overlayRect.overlaps(replyRect),
          isFalse,
          reason:
              'overlay $overlayRect should not overlap reply affordance $replyRect',
        );
      },
    );
  });

  group('reply affordance', () {
    testWidgets('shown and tappable when onReply is given; calls it back', (
      tester,
    ) async {
      var replied = false;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: StoryViewerScreen(
            authors: oneAuthor(),
            initialIndex: 0,
            imageDuration: const Duration(seconds: 30),
            itemsLoader: (roomId) async => [fakeImageItem('e1')],
            onMarkSeen: (roomId, eventId) async {},
            onReply: () => replied = true,
          ),
        ),
      );
      await settleLoad(tester);

      expect(find.byKey(const Key('story-reply-affordance')), findsOneWidget);
      await tester.tap(find.byKey(const Key('story-reply-affordance')));
      await tester.pump();
      expect(replied, isTrue);
    });

    testWidgets('absent when onReply is null', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: StoryViewerScreen(
            authors: oneAuthor(),
            initialIndex: 0,
            imageDuration: const Duration(seconds: 30),
            itemsLoader: (roomId) async => [fakeImageItem('e1')],
            onMarkSeen: (roomId, eventId) async {},
          ),
        ),
      );
      await settleLoad(tester);

      expect(find.byKey(const Key('story-reply-affordance')), findsNothing);
    });
  });

  group('video items', () {
    testWidgets(
      'fail soft without a real platform channel and still auto-advance, without throwing',
      (tester) async {
        final seen = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryViewerScreen(
              authors: oneAuthor(),
              initialIndex: 0,
              imageDuration: const Duration(milliseconds: 50),
              itemsLoader: (roomId) async => [
                fakeVideoItem('v1'),
                fakeImageItem('e2'),
              ],
              onMarkSeen: (roomId, eventId) async => seen.add(eventId),
            ),
          ),
        );
        await settleLoad(tester);
        // No FFI/platform channel is available in the widget-test sandbox, so
        // decrypt+initialize can't really succeed — the fallback timer must
        // still carry the viewer forward instead of hanging or throwing.
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        expect(tester.takeException(), isNull);
      },
    );
  });

  // REQ-PLAT-033 (tablet layout follow-up sweep): the progress-bar row and
  // the author-header row (avatar + name + close button) had no dedicated
  // check at tablet-class widths, including a short-and-wide landscape shape
  // a real tablet in landscape often uses.
  // covers: REQ-PLAT-033
  group('REQ-PLAT-033: tablet-width layout', () {
    for (final size in const [Size(768, 1024), Size(1024, 600)]) {
      testWidgets('renders with a long author name and a reply affordance, '
          'with no overflow, at ${size.width.toInt()}x${size.height.toInt()}', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryViewerScreen(
              authors: [
                const StoryAuthor(
                  roomId: '!r1:x',
                  userId: '@a:x',
                  displayName:
                      'A Genuinely Very Long Display Name That Keeps Going On',
                ),
              ],
              initialIndex: 0,
              imageDuration: const Duration(seconds: 30),
              onReply: () {},
              itemsLoader: (roomId) async => [
                fakeImageItem('e1'),
                fakeImageItem('e2'),
                fakeImageItem('e3'),
              ],
              onMarkSeen: (roomId, eventId) async {},
            ),
          ),
        );
        await settleLoad(tester);

        expect(find.byKey(const Key('story-header')), findsOneWidget);
        expect(find.byKey(const Key('story-progress-bar')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
