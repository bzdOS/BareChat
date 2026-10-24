// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-MISC-025: `deleteStory` existed as a complete three-layer FFI chain
// (MatrixBackend/RustSdkBackend/BareChatBackend) with no UI ever calling it —
// a story could be posted and viewed but never taken down before it expired.
// These tests drive the REAL StoryViewerScreen (not a stand-in) through its
// itemsLoader/onDeleteStory/currentUserId DI seams — the same pattern
// story_viewer_test.dart already established for itemsLoader/onMarkSeen —
// proving:
//  - the delete action is gated to the story's AUTHOR, matched against the
//    item's own server-stamped `sender` field (never a client-displayed
//    name — see StoryItem.fromJson, which reads it straight off the event),
//  - a destructive confirmation (this codebase's shared confirmDialog, reused
//    rather than reimplemented) stands between the tap and the actual call,
//  - cancelling leaves the story untouched and makes no backend call,
//  - confirming calls deleteStory with the right (roomId, eventId) and
//    removes the item locally right away, without waiting for a sync,
//  - deleting the only remaining item closes the viewer,
//  - a failed delete call surfaces an error and leaves the item in place.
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

Map<String, dynamic> fakeImageItem(String eventId, {String sender = '@a:x'}) =>
    {
      'event_id': eventId,
      'sender': sender,
      'ts': 1000,
      'story_media_msgtype': 'm.image',
      'file': fakeFile(),
      'info': {'mimetype': 'image/png', 'w': 1080, 'h': 1920},
      'redacted': false,
    };

List<StoryAuthor> oneAuthor() => [
  const StoryAuthor(roomId: '!r1:x', userId: '@a:x', displayName: 'Alice'),
];

/// Same rationale as story_viewer_test.dart's own settleLoad: L10n's
/// generated delegate uses deferred (`loadLibrary()`) per-locale imports, so
/// the first nonzero-duration pump has to come first, and `imageDuration` is
/// always long (30s) in this file so the auto-advance timer never fires
/// mid-test and races the assertions below.
Future<void> settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  group('REQ-MISC-025: delete gated to the story author', () {
    testWidgets('no delete button when the viewer is not the author', (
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
            currentUserId: '@someone-else:x',
            itemsLoader: (roomId) async => [
              fakeImageItem('e1', sender: '@a:x'),
            ],
            onMarkSeen: (roomId, eventId) async {},
          ),
        ),
      );
      await settle(tester);

      expect(find.byKey(const Key('story-delete-button')), findsNothing);
      // Sanity: the story itself did render, so the absence above is the
      // gate working, not a load failure.
      expect(find.byKey(const Key('story-media-e1')), findsOneWidget);
    });

    testWidgets('delete button appears when the viewer IS the author', (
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
            currentUserId: '@a:x',
            itemsLoader: (roomId) async => [
              fakeImageItem('e1', sender: '@a:x'),
            ],
            onMarkSeen: (roomId, eventId) async {},
          ),
        ),
      );
      await settle(tester);

      expect(find.byKey(const Key('story-delete-button')), findsOneWidget);
    });

    testWidgets(
      'per-item gating: an author viewing their OWN feed still cannot delete a '
      "different sender's item in the same room",
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryViewerScreen(
              authors: oneAuthor(),
              initialIndex: 0,
              imageDuration: const Duration(seconds: 30),
              currentUserId: '@a:x',
              itemsLoader: (roomId) async => [
                fakeImageItem('e1', sender: '@somebody-else:x'),
              ],
              onMarkSeen: (roomId, eventId) async {},
            ),
          ),
        );
        await settle(tester);

        expect(find.byKey(const Key('story-delete-button')), findsNothing);
      },
    );
  });

  group('REQ-MISC-025: confirmation gate', () {
    testWidgets(
      'tapping delete then Cancel makes no backend call and leaves the story shown',
      (tester) async {
        final calls = <List<String>>[];
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryViewerScreen(
              authors: oneAuthor(),
              initialIndex: 0,
              imageDuration: const Duration(seconds: 30),
              currentUserId: '@a:x',
              itemsLoader: (roomId) async => [fakeImageItem('e1')],
              onMarkSeen: (roomId, eventId) async {},
              onDeleteStory: (roomId, eventId) async =>
                  calls.add([roomId, eventId]),
            ),
          ),
        );
        await settle(tester);

        await tester.tap(find.byKey(const Key('story-delete-button')));
        await settle(tester);
        expect(find.text('Delete story?'), findsOneWidget);

        await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
        await settle(tester);

        expect(calls, isEmpty);
        expect(find.byKey(const Key('story-media-e1')), findsOneWidget);
      },
    );

    testWidgets(
      'confirming calls deleteStory with the right room/event id and advances past the '
      'removed item without waiting for a sync',
      (tester) async {
        final calls = <List<String>>[];
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryViewerScreen(
              authors: oneAuthor(),
              initialIndex: 0,
              imageDuration: const Duration(seconds: 30),
              currentUserId: '@a:x',
              itemsLoader: (roomId) async => [
                fakeImageItem('e1'),
                fakeImageItem('e2'),
              ],
              onMarkSeen: (roomId, eventId) async {},
              onDeleteStory: (roomId, eventId) async =>
                  calls.add([roomId, eventId]),
            ),
          ),
        );
        await settle(tester);
        expect(find.byKey(const Key('story-media-e1')), findsOneWidget);

        await tester.tap(find.byKey(const Key('story-delete-button')));
        await settle(tester);
        await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
        await settle(tester);

        expect(calls, [
          ['!r1:x', 'e1'],
        ]);
        // Moved on to the next item locally — no sync, no reload, just the
        // same "skip past it" engine already used for server-redacted items.
        expect(find.byKey(const Key('story-media-e1')), findsNothing);
        expect(find.byKey(const Key('story-media-e2')), findsOneWidget);
      },
    );

    testWidgets('deleting the only remaining item closes the viewer', (
      tester,
    ) async {
      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          navigatorKey: navKey,
          home: const Scaffold(body: Text('base')),
        ),
      );
      // Nonzero-duration pump: navKey.currentState is null until
      // Localizations resolves and the Navigator actually mounts — same
      // precedent as story_viewer_test.dart's "auto-advance" group.
      await tester.pump(const Duration(milliseconds: 100));
      navKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => StoryViewerScreen(
            authors: oneAuthor(),
            initialIndex: 0,
            imageDuration: const Duration(seconds: 30),
            currentUserId: '@a:x',
            itemsLoader: (roomId) async => [fakeImageItem('e1')],
            onMarkSeen: (roomId, eventId) async {},
            onDeleteStory: (roomId, eventId) async {},
          ),
        ),
      );
      await settle(tester);
      expect(find.byType(StoryViewerScreen), findsOneWidget);

      await tester.tap(find.byKey(const Key('story-delete-button')));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await settle(tester);
      // The deleted item's own controller is disposed by now (no more
      // ticker), so — unlike the long-running 30s progress animation
      // elsewhere in this file — it's safe to let the pop's route
      // transition actually finish here instead of guessing a bounded
      // pump duration for it.
      await tester.pumpAndSettle();

      expect(find.byType(StoryViewerScreen), findsNothing);
      expect(find.text('base'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'a failed delete call surfaces an error and leaves the item in place',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryViewerScreen(
              authors: oneAuthor(),
              initialIndex: 0,
              imageDuration: const Duration(seconds: 30),
              currentUserId: '@a:x',
              itemsLoader: (roomId) async => [fakeImageItem('e1')],
              onMarkSeen: (roomId, eventId) async {},
              onDeleteStory: (roomId, eventId) async =>
                  throw Exception('M_FORBIDDEN'),
            ),
          ),
        );
        await settle(tester);

        await tester.tap(find.byKey(const Key('story-delete-button')));
        await settle(tester);
        await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
        await settle(tester);

        // The item survives the failed call — this is what proves the failure
        // path doesn't optimistically remove it.
        expect(find.byKey(const Key('story-media-e1')), findsOneWidget);
        expect(find.textContaining('Delete failed'), findsOneWidget);
      },
    );
  });
}
