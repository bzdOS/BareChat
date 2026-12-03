// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Widget tests for StoriesBar (Stories feature — see stories_bar.dart's file
// doc comment for the backend-contract/DI-seam rationale). Since
// BareChatBackend().storyFeed() doesn't exist yet in this worktree (a
// sibling block is building it in parallel), every test drives the widget
// through its [StoriesBar.feedLoader]/[StoriesBar.onOpenAuthor] DI seams
// with fake data shaped exactly like the documented backend contract —
// nothing here touches the real backend or FFI.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/widgets/stories_bar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show StoriesBarKeys;

Map<String, dynamic> fakeAuthor({
  required String roomId,
  required String userId,
  String? displayName,
  bool hasUnseen = true,
}) => {
  'room_id': roomId,
  'user_id': userId,
  'display_name': displayName ?? userId,
  'avatar_url': null,
  'latest_ts': 1000,
  'has_unseen': hasUnseen,
};

Widget harness(Widget child, {List<NavigatorObserver> observers = const []}) =>
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      navigatorObservers: observers,
      home: Scaffold(body: child),
    );

/// Counts `Navigator.push` calls, independent of what the pushed route does
/// afterwards. Needed because the default (no-onOpenAuthor) push target is
/// a real [StoryViewerScreen] with no real backend to load from — it fails
/// soft and pops itself back off within a couple of pumps, so asserting on
/// "is StoryViewerScreen still in the tree" races that self-close instead
/// of testing what this widget is actually responsible for (that the tap
/// pushed a route at all).
class _RecordingNavigatorObserver extends NavigatorObserver {
  int pushCount = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushCount++;
  }
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // storiesEnabled isn't in kSettings yet (REQ-MISC-018's settings UI is a
    // sibling block's job) — AppState().setBool works for any key
    // regardless, so tests can flip the gate without waiting for that.
    await AppState().setBool(SettingKeys.storiesEnabled, true);
  });

  group('visibility gate', () {
    testWidgets('renders nothing when storiesEnabled is off', (tester) async {
      await AppState().setBool(SettingKeys.storiesEnabled, false);
      await tester.pumpWidget(
        harness(
          StoriesBar(
            feedLoader: () async => [
              fakeAuthor(roomId: '!r:x', userId: '@a:x'),
            ],
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();

      expect(find.byType(ListView), findsNothing);
      expect(find.byKey(const Key('story-ring')), findsNothing);
      expect(find.byKey(const Key('add-story-slot')), findsNothing);
    });
  });

  group('rendering the feed', () {
    testWidgets(
      'one ring-avatar per author, plus the add-story slot when onAddStory is given',
      (tester) async {
        await tester.pumpWidget(
          harness(
            StoriesBar(
              onAddStory: () {},
              feedLoader: () async => [
                fakeAuthor(roomId: '!r1:x', userId: '@a:x'),
                fakeAuthor(roomId: '!r2:x', userId: '@b:x'),
                fakeAuthor(roomId: '!r3:x', userId: '@c:x'),
              ],
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('add-story-slot')), findsOneWidget);
        expect(find.byKey(const Key('story-ring')), findsNWidgets(3));
      },
    );

    testWidgets('no add-story slot when onAddStory is null', (tester) async {
      await tester.pumpWidget(
        harness(
          StoriesBar(
            feedLoader: () async => [
              fakeAuthor(roomId: '!r1:x', userId: '@a:x'),
            ],
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('add-story-slot')), findsNothing);
      expect(find.byKey(const Key('story-ring')), findsOneWidget);
    });

    testWidgets(
      'an unseen author gets a gradient ring; a seen author gets a flat outline ring',
      (tester) async {
        await tester.pumpWidget(
          harness(
            StoriesBar(
              feedLoader: () async => [
                fakeAuthor(
                  roomId: '!unseen:x',
                  userId: '@a:x',
                  hasUnseen: true,
                ),
                fakeAuthor(roomId: '!seen:x', userId: '@b:x', hasUnseen: false),
              ],
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();

        final rings = tester
            .widgetList<Container>(find.byKey(const Key('story-ring')))
            .toList();
        expect(rings, hasLength(2));

        final unseenDecoration = rings[0].decoration as BoxDecoration;
        expect(unseenDecoration.gradient, isNotNull);
        expect(unseenDecoration.color, isNull);

        final seenDecoration = rings[1].decoration as BoxDecoration;
        expect(seenDecoration.gradient, isNull);
        expect(seenDecoration.color, isNotNull);
      },
    );

    testWidgets(
      'a failed feed load fails soft to an empty feed, not a stuck spinner',
      (tester) async {
        await tester.pumpWidget(
          harness(
            StoriesBar(
              onAddStory: () {},
              feedLoader: () async => throw Exception('network down'),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('add-story-slot')), findsOneWidget);
        expect(find.byKey(const Key('story-ring')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('storyRingDecoration (pure function)', () {
    test('unseen is a two-color gradient with no flat color', () {
      final scheme = ColorScheme.fromSeed(seedColor: Colors.blue);
      final decoration = storyRingDecoration(scheme, true);
      expect(decoration.gradient, isNotNull);
      expect(decoration.color, isNull);
    });

    test('seen is a flat muted color with no gradient', () {
      final scheme = ColorScheme.fromSeed(seedColor: Colors.blue);
      final decoration = storyRingDecoration(scheme, false);
      expect(decoration.gradient, isNull);
      expect(decoration.color, scheme.outlineVariant);
    });
  });

  group('opening the viewer', () {
    testWidgets(
      'tapping an avatar calls onOpenAuthor with the loaded list and tapped index',
      (tester) async {
        List<StoryAuthor>? gotAuthors;
        int? gotIndex;
        await tester.pumpWidget(
          harness(
            StoriesBar(
              onOpenAuthor: (context, authors, index) {
                gotAuthors = authors;
                gotIndex = index;
              },
              feedLoader: () async => [
                fakeAuthor(roomId: '!r1:x', userId: '@a:x'),
                fakeAuthor(roomId: '!r2:x', userId: '@b:x'),
              ],
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(StoriesBarKeys.storyAvatar('!r2:x')));
        await tester.pump();

        expect(gotAuthors?.length, 2);
        expect(gotIndex, 1);
      },
    );

    testWidgets(
      'with no onOpenAuthor override, tapping an avatar pushes a route for StoryViewerScreen',
      (tester) async {
        final observer = _RecordingNavigatorObserver();
        await tester.pumpWidget(
          harness(
            StoriesBar(
              feedLoader: () async => [
                fakeAuthor(roomId: '!r1:x', userId: '@a:x'),
              ],
            ),
            observers: [observer],
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();
        final pushesBefore = observer.pushCount;

        await tester.tap(find.byKey(StoriesBarKeys.storyAvatar('!r1:x')));

        // Navigator.push fires didPush synchronously, so this doesn't need
        // a pump to observe — deliberately not asserting on
        // find.byType(StoryViewerScreen) here: with no itemsLoader override
        // it hits the real (nonexistent-in-this-worktree) backend call,
        // fails soft, and pops itself back off within a couple of pumps —
        // racing that self-close instead of testing the push itself.
        expect(observer.pushCount, pushesBefore + 1);
      },
    );

    testWidgets(
      'REQ-MISC-025: reloads the feed when the pushed viewer route returns, so a '
      'deleted story\'s ring disappears without waiting for a sync',
      (tester) async {
        var loadCount = 0;
        await tester.pumpWidget(
          harness(
            StoriesBar(
              feedLoader: () async {
                loadCount++;
                return [fakeAuthor(roomId: '!r1:x', userId: '@a:x')];
              },
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();
        expect(loadCount, 1);

        await tester.tap(find.byKey(StoriesBarKeys.storyAvatar('!r1:x')));
        await tester.pump();
        // With no itemsLoader override the pushed real StoryViewerScreen
        // hits BareChatBackend() with no live session, fails soft, and
        // pops itself back off — same precedent as the "pushes a route"
        // test above. Once back, `_open` must have reloaded the feed.
        await tester.pumpAndSettle();

        expect(loadCount, 2);
      },
    );

    testWidgets(
      'tapping the add-story slot calls onAddStory, not onOpenAuthor',
      (tester) async {
        var addTapped = false;
        await tester.pumpWidget(
          harness(
            StoriesBar(
              onAddStory: () => addTapped = true,
              onOpenAuthor: (context, authors, index) =>
                  fail('onOpenAuthor should not be called for the add slot'),
              feedLoader: () async => [
                fakeAuthor(roomId: '!r1:x', userId: '@a:x'),
              ],
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('add-story-slot')));
        await tester.pump();

        expect(addTapped, isTrue);
      },
    );
  });

  // REQ-PLAT-033 (tablet layout follow-up sweep): the horizontally-scrolling
  // author-ring ListView had no dedicated check at tablet-class widths,
  // including a short-and-wide landscape shape a real tablet in landscape
  // often uses — a wide bar with many long display names is exactly the
  // shape most likely to expose a ring/label that doesn't actually scroll or
  // clip its own name label.
  // covers: REQ-PLAT-033
  group('REQ-PLAT-033: tablet-width layout', () {
    for (final size in const [Size(768, 1024), Size(1024, 600)]) {
      testWidgets('renders many long-named authors with no overflow at '
          '${size.width.toInt()}x${size.height.toInt()}', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          harness(
            StoriesBar(
              feedLoader: () async => [
                for (var i = 0; i < 8; i++)
                  fakeAuthor(
                    roomId: '!r$i:x',
                    userId: '@user$i:x',
                    displayName: 'A Genuinely Very Long Display Name Number $i',
                  ),
              ],
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();

        expect(find.byType(ListView), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
