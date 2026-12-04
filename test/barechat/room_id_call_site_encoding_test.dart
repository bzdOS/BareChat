// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Task 544: the app's own navigations must encode the room id, so a `#` in it
// cannot be read as the start of a URI fragment.
//
// Measured before this file existed: `go('/bc/rooms/$roomId')` with
// roomId = `!#seed433-decrypt:localhost:localhost` hands `:roomid` the value
// `!` — `#` starts a fragment, the path ends there, and everything downstream
// (timeline /messages, settings, media, members) addresses a room called `!`.
// The router now reassembles such an id from the fragment (461, in main), but
// that is the repair half; this file measures what routing does with the
// encoded and the raw form. (The former lib/ text walk over call sites was
// deleted: reading source as text is not a test. Needs seam in lib/: a single
// room-location builder the call sites share, so a behaviour test can call it.)
import 'package:barechat/config/routes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

void main() {
  group('an encoded location survives routing', () {
    Future<(String, String)> routed(
      WidgetTester tester,
      String location,
    ) async {
      String? seen;
      var fragment = '';
      late final GoRouter router;
      router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(body: Text('r')),
          ),
          GoRoute(
            path: '/bc/rooms/:roomid',
            builder: (context, state) {
              seen = roomIdFromRoute(state);
              fragment = state.uri.fragment;
              return const Scaffold(body: Text('room'));
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      router.go(location);
      await tester.pumpAndSettle();
      return (seen!, fragment);
    }

    testWidgets('the encoded form the call sites now build resolves whole', (
      tester,
    ) async {
      const id = '!#seed433-decrypt:localhost:localhost';
      final (seen, fragment) = await routed(
        tester,
        '/bc/rooms/${Uri.encodeComponent(id)}',
      );
      expect(
        seen,
        id,
        reason: 'encoded, the id needs no fragment repair at all',
      );
      expect(
        fragment,
        isEmpty,
        reason:
            'and it leaves no fragment behind — nothing downstream can '
            'read the location and get a different answer',
      );
    });

    testWidgets('the raw form only survives thanks to the router repair, and '
        'it leaves a fragment behind', (tester) async {
      // The point of encoding, stated as a measurement rather than a claim:
      // unencoded, the id arrives whole ONLY because roomIdFromRoute puts the
      // fragment back — and while it does, the location the router holds is a
      // path plus a fragment, which is exactly what the timeline used to read
      // as the truncated `!`.
      final (seen, fragment) = await routed(
        tester,
        '/bc/rooms/!#seed433-decrypt:localhost:localhost',
      );
      expect(
        fragment,
        'seed433-decrypt:localhost:localhost',
        reason: 'falsification: the raw form really does split the location',
      );
      expect(
        Uri.parse('/bc/rooms/!#seed433-decrypt:localhost:localhost').path,
        '/bc/rooms/!',
        reason: 'and the path the raw form produces is the truncated one',
      );
      expect(
        seen,
        '!#seed433-decrypt:localhost:localhost',
        reason:
            'the repair covers it today; the encoding means it never has '
            'to',
      );
    });

    testWidgets('an id with only the usual characters is unaffected', (
      tester,
    ) async {
      const id = '!abc123:localhost';
      final (seen, fragment) = await routed(
        tester,
        '/bc/rooms/${Uri.encodeComponent(id)}',
      );
      expect(seen, id);
      expect(fragment, isEmpty);
    });
  });
}
