// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Tests for openDmAndReplyToStory (FC #276): the glue that a story viewer's
// "reply" action is meant to call — open/reuse a DM with the story's author,
// then hand the real story BCEvent to the new room so its composer opens
// already pointed at real context (see BCChatView.initialReplyTo).
//
// story_viewer.dart (S2's widget) doesn't exist in this worktree yet, so
// there's nothing to wire this INTO end-to-end here — these tests instead
// verify this function's own glue logic in isolation via its createDm/
// navigate injection seams, without needing a live Matrix session or a real
// GoRouter navigation stack.
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/story_reply.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  BCEvent story() => BCEvent(
    'story1',
    senderId: '@alice:example.org',
    body: 'Sunset!',
    messageType: 'im.barechat.story',
    eventType: 'm.room.message',
    originServerTs: DateTime.now().millisecondsSinceEpoch,
    content: {
      'msgtype': 'im.barechat.story',
      'body': 'Sunset!',
      'url': 'mxc://example.org/abc',
    },
  );

  Future<BuildContext> pumpContext(WidgetTester tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              ctx = context;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    return ctx;
  }

  testWidgets(
    'creates a DM with the story author and navigates with the real story event attached',
    (tester) async {
      final ctx = await pumpContext(tester);
      final createCalls = <String>[];
      final navigateCalls = <MapEntry<String, Object?>>[];
      final storyEvent = story();

      await openDmAndReplyToStory(
        ctx,
        authorUserId: '@alice:example.org',
        storyEvent: storyEvent,
        createDm: (uid) async {
          createCalls.add(uid);
          return '!dm1:example.org';
        },
        navigate: (path, {extra}) => navigateCalls.add(MapEntry(path, extra)),
      );

      expect(createCalls, ['@alice:example.org']);
      expect(navigateCalls, hasLength(1));
      // The location is built with the id ENCODED, which is what every room
      // navigation in lib/ does now: a raw `#` in an id starts a URI fragment and
      // the path is cut there. Spelled through Uri.encodeComponent rather than as
      // a literal so this test states the rule instead of one instance of it.
      expect(
        navigateCalls.single.key,
        '/bc/rooms/${Uri.encodeComponent('!dm1:example.org')}',
      );
      final extra = navigateCalls.single.value;
      expect(extra, isA<Map>());
      // Must be the *actual* story event object, not a re-derived summary —
      // that's the whole point of FC #276 (real context, not a hint).
      expect((extra as Map)['replyTo'], same(storyEvent));
    },
  );

  testWidgets('does not navigate when DM creation fails to return a room id', (
    tester,
  ) async {
    final ctx = await pumpContext(tester);
    var navigated = false;

    await openDmAndReplyToStory(
      ctx,
      authorUserId: '@alice:example.org',
      storyEvent: story(),
      createDm: (uid) async => null,
      navigate: (path, {extra}) => navigated = true,
    );

    expect(navigated, isFalse);
  });

  testWidgets('a DM-creation error is shown to the user instead of crashing', (
    tester,
  ) async {
    final ctx = await pumpContext(tester);
    var navigated = false;

    await openDmAndReplyToStory(
      ctx,
      authorUserId: '@alice:example.org',
      storyEvent: story(),
      createDm: (uid) async => throw Exception('network down'),
      navigate: (path, {extra}) => navigated = true,
    );
    await tester.pump();

    expect(navigated, isFalse);
    expect(find.textContaining('network down'), findsOneWidget);
  });
}
