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
// that is the repair half; this file guards the half that prevents the damage:
// the call sites encode, so there is no fragment to repair.
//
// The contract test walks lib/ rather than listing files, because the failure
// mode is "someone adds a sixth call site", not "someone edits these five".
import 'dart:io';

import 'package:barechat/config/routes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

/// Every `/bc/rooms/…` navigation literal in lib/, with its line.
List<String> roomNavigations() {
  final found = <String>[];
  for (final file
      in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
    final lines = file.readAsStringSync().split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final trimmed = line.trimLeft();
      if (trimmed.startsWith('//') || trimmed.startsWith('///')) continue;
      if (line.contains('/bc/rooms/')) {
        found.add('${file.path}:${i + 1} $trimmed');
      }
    }
  }
  return found;
}

void main() {
  group('every room navigation in lib/ encodes the id', () {
    test('no call site interpolates a room id into the path raw', () {
      final raw = roomNavigations()
          .where((line) => !line.contains('encodeComponent'))
          // The one legitimate shape: a route pattern or a doc line that names
          // the path without building a location from an id.
          .where((line) => !line.contains("path: '/bc/rooms"))
          .toList();

      expect(
        raw,
        isEmpty,
        reason:
            'a room id with \'#\' in it is cut at the fragment when the '
            'path is built raw; encode the segment with '
            'Uri.encodeComponent(roomId)',
      );
    });

    test('the guard sees the navigations it is meant to guard', () {
      // Falsification: if the walk stopped finding anything, the test above
      // would pass forever.
      final all = roomNavigations();
      expect(
        all.length,
        greaterThan(20),
        reason:
            'the app builds room locations from many places; a count '
            'this low means the walk is broken, not that the app is tidy',
      );
      expect(
        all.where((l) => l.contains('encodeComponent')).length,
        all.length,
      );
    });
  });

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
