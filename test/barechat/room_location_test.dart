// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// roomLocation() is the single builder of `/bc/rooms/<id>[suffix]`. Behaviour:
// whatever id goes in, the router resolves `:roomid` back to that exact id.
import 'package:barechat/barechat/ui/room_location.dart';
import 'package:barechat/config/routes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

const _ids = <String>[
  '!abc:localhost',
  '!#seed433-decrypt:localhost:localhost',
  '!a/b:localhost',
  '!a?b=c:localhost',
  '!with space:localhost',
  '!юникод日本:example.org',
  '!100%:localhost',
];

void main() {
  test('normal ids keep the exact historical output', () {
    expect(roomLocation('!abc:localhost'), '/bc/rooms/!abc%3Alocalhost');
    expect(
      roomLocation('!abc:localhost', suffix: '/call?video=true'),
      '/bc/rooms/!abc%3Alocalhost/call?video=true',
    );
  });

  for (final id in _ids) {
    testWidgets('round-trips through the router: $id', (tester) async {
      for (final suffix in const [
        '',
        '/call',
        '/call?video=true',
        '/members',
        '/settings',
        '/media',
        '?event=%24evt1',
      ]) {
        String? seen;
        final router = GoRouter(
          initialLocation: '/',
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(body: Text('r')),
            ),
            GoRoute(
              path: '/bc/rooms/:roomid',
              builder: (_, state) {
                seen = roomIdFromRoute(state);
                return const Scaffold(body: Text('room'));
              },
              routes: [
                for (final s in const ['call', 'members', 'settings', 'media'])
                  GoRoute(
                    path: s,
                    builder: (_, state) {
                      seen = roomIdFromRoute(state);
                      return const Scaffold(body: Text('sub'));
                    },
                  ),
              ],
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(MaterialApp.router(routerConfig: router));
        router.go(roomLocation(id, suffix: suffix));
        await tester.pumpAndSettle();
        expect(seen, id, reason: 'suffix "$suffix"');
        // The location is one path segment for the id.
        final u = Uri.parse(roomLocation(id, suffix: suffix));
        expect(u.pathSegments[2], id);
      }
    });
  }
}
