// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/config/routes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('room_id_route_roundtrip_test.dart', () {
    // Where does a room id lose its tail?
    //
    // The device audit asked the server about a room called `!` while the state
    // requests for the same room went out whole. The request builder was measured
    // and is innocent — it escapes the hash correctly. So the loss is on the way
    // to the builder, and the two places it can happen are both offline: the trip
    // a location takes through the router, and the id the room list hands to that
    // location in the first place.
    //
    // This is the first of the two: a live router, the app's own route shape, and
    // an id whose local part contains `#`. Whatever comes out is printed before it
    // is asserted, because the point is to see the value, not to pass a test.

    testWidgets('a room id with a hash survives the router, encoded once', (
      tester,
    ) async {
      final seen = <String>[];

      final router = GoRouter(
        initialLocation: '/bc/rooms/!a%23b%3Ac',
        routes: [
          GoRoute(
            path: '/bc/rooms',
            builder: (context, state) => const SizedBox.shrink(),
            routes: [
              GoRoute(
                path: ':roomid',
                builder: (context, state) {
                  final parameter = state.pathParameters['roomid'] ?? '';
                  final recovered = roomIdFromRoute(state);
                  seen.add('parameter=$parameter recovered=$recovered');
                  return const SizedBox.shrink();
                },
              ),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();

      // ignore: avoid_print
      print('ROUTER ${seen.isEmpty ? "route never built" : seen.first}');

      expect(seen, isNotEmpty, reason: 'the route must have been built');
      final line = seen.first;
      expect(
        line,
        contains('recovered=!a#b:c'),
        reason: 'the id the chat screen receives must be whole: $line',
      );
      expect(
        line,
        isNot(contains('recovered=! ')),
        reason: 'and must not be cut at the hash: $line',
      );
    });
  });

  group('room_list_id_intact_test.dart', () {
    // The other half: is the id whole before it is ever navigated to.
    //
    // The router was measured and hands the id through intact, and the request
    // builder was measured and escapes it correctly. That leaves the id the room
    // list itself holds: if a `#` in a local part is lost on the way in from the
    // server's own room list, then every later stage is being handed a room called
    // `!` and none of them can tell.
    //
    // So this parses a room exactly as a sync response would deliver one — the
    // shape the server sends — and prints what came out.

    test('a room whose local part contains a hash keeps its whole id', () {
      // The shape the server sends for a joined room, id included.
      const fromServer = <String, dynamic>{
        'id': '!a#b:c',
        'name': 'Hashed',
        'is_direct_chat': false,
        'is_space': false,
      };

      final room = BCRoom.fromJson(fromServer);

      // ignore: avoid_print
      print('ROOM-LIST id="${room.id}"');

      expect(
        room.id,
        '!a#b:c',
        reason:
            'the id must survive parsing: everything downstream is handed '
            'this string, and a room called "!" is not a room',
      );
    });
  });
}
