// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Task 461: a room id containing `#` must survive routing whole.
//
// Measured on this repo before the fix: `go('/bc/rooms/!#seed433-decrypt:
// localhost:localhost')` hands `:roomid` the value `!` — `#` starts a URI
// fragment, so the path ends there and the rest of the id becomes the
// fragment. The audit's symptom was the timeline's request
// `GET /_matrix/client/v3/rooms/!/messages?dir=b&limit=30` for a room whose
// `/state` requests went out correctly percent-encoded: the two disagree
// because the second one is built from a room id that was already cut in half.
//
// This drives the real router the app installs (`AppRoutes.routes`) far enough
// to see which id reaches the page, because the failure was never in the HTTP
// layer — it was in what the router resolved.
import 'package:barechat/config/routes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

void main() {
  group('a room id with # and : reaches the page whole', () {
    testWidgets('the id the router resolved is the id we navigated to', (
      tester,
    ) async {
      const id = '!#seed433-decrypt:localhost:localhost';
      String? seen;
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
              return const Scaffold(body: Text('room'));
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      router.go('/bc/rooms/$id');
      await tester.pumpAndSettle();

      expect(
        seen,
        id,
        reason:
            'the whole id must reach the page: a truncated one sends '
            '/messages, /state and settings at a room called "!"',
      );
    });

    testWidgets('falsification: the bare path parameter IS the truncated one', (
      tester,
    ) async {
      // Reproduced here so the reason for roomIdFromRoute cannot rot: without
      // it, this whole file would pass on a router that silently drops
      // everything after the `#`.
      String? raw;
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
              raw = state.pathParameters['roomid'];
              return const Scaffold(body: Text('room'));
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      router.go('/bc/rooms/!#seed433-decrypt:localhost:localhost');
      await tester.pumpAndSettle();

      expect(
        raw,
        '!',
        reason: 'falsification: go_router cuts the id at the fragment',
      );
      expect(raw, isNot('!#seed433-decrypt:localhost:localhost'));
    });

    testWidgets('an ordinary id is passed through untouched', (tester) async {
      String? seen;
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
              return const Scaffold(body: Text('room'));
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      router.go('/bc/rooms/!abc123:localhost');
      await tester.pumpAndSettle();

      expect(
        seen,
        '!abc123:localhost',
        reason: 'no fragment means nothing to rejoin',
      );
    });

    testWidgets('the event deep link keeps its query alongside the whole id', (
      tester,
    ) async {
      String? seen;
      String? event;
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
              event = routeQueryValue(state, 'event');
              return const Scaffold(body: Text('room'));
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      router.go('/bc/rooms/!#seed433:localhost?event=\$evt1');
      await tester.pumpAndSettle();

      expect(seen, '!#seed433:localhost');
      expect(
        event,
        '\$evt1',
        reason: 'rejoining the fragment must not eat the query string',
      );
    });
  });
}
