// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Who is asked for a picture and with what: real local servers, one the
// account's own and one not.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/media_request.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

/// A server that records the access header of every request.
Future<(HttpServer, List<String?>)> _serve([
  String Function()? redirectTo,
]) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final seen = <String?>[];
  server.listen((request) {
    seen.add(request.headers.value(HttpHeaders.authorizationHeader));
    if (request.uri.path == '/away') {
      request.response
        ..statusCode = HttpStatus.temporaryRedirect
        ..headers.set(HttpHeaders.locationHeader, redirectTo!());
    } else {
      request.response.add(_png);
    }
    request.response.close();
  });
  return (server, seen);
}

Future<bool> _loads(ImageProvider provider) {
  final done = Completer<bool>();
  provider
      .resolve(ImageConfiguration.empty)
      .addListener(
        ImageStreamListener(
          (_, _) => done.isCompleted ? null : done.complete(true),
          onError: (_, _) => done.isCompleted ? null : done.complete(false),
        ),
      );
  return done.future.timeout(const Duration(seconds: 10));
}

void main() {
  late HttpServer own, other;
  late List<String?> ownSaw, otherSaw;
  late String ownUrl, otherUrl;
  var redirect = '';

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  setUp(() async {
    HttpOverrides.global = null;
    (own, ownSaw) = await _serve(() => redirect);
    (other, otherSaw) = await _serve();
    ownUrl = 'http://127.0.0.1:${own.port}';
    otherUrl = 'http://127.0.0.1:${other.port}';
    MediaImage.debugAccess = () => (server: ownUrl, token: 'secret');
    PaintingBinding.instance.imageCache.clear();
  });

  tearDown(() async {
    MediaImage.debugAccess = null;
    await own.close(force: true);
    await other.close(force: true);
  });

  test('the own server gets the access header', () async {
    expect(await _loads(MediaImage('$ownUrl/a.png')), isTrue);
    expect(ownSaw, ['Bearer secret']);
  });

  test('another server is not asked at all', () async {
    expect(await _loads(MediaImage('$otherUrl/a.png')), isFalse);
    expect(otherSaw, isEmpty);
  });

  test('a redirect elsewhere is followed without the header', () async {
    redirect = '$otherUrl/b.png';
    expect(await _loads(MediaImage('$ownUrl/away')), isTrue);
    expect(ownSaw, ['Bearer secret']);
    expect(otherSaw, [null]);
  });

  test('the same machine under another name is not the own server', () async {
    redirect = 'http://localhost:${own.port}/b.png';
    expect(await _loads(MediaImage('$ownUrl/away')), isTrue);
    expect(ownSaw, ['Bearer secret', null]);
  });

  test('only a well formed mxc reference becomes an address', () {
    String at(String ref) =>
        resolveMxcUrl(ref, homeserver: 'https://hs.example', userId: null);
    expect(
      at('mxc://m.example/abc'),
      'https://hs.example/_matrix/client/v1/media/download/m.example/abc',
    );
    for (final ref in [
      'https://other.example/a.png',
      'http://hs.example/a.png',
      'file:///etc/hosts',
      'data:image/png;base64,AAAA',
      'mxc://m.example',
      'mxc://m.example/a/b',
      'mxc://m.example/..',
      'mxc://user@other.example/a',
      'mxc://m.example/a?x=1',
      '',
    ]) {
      expect(at(ref), '', reason: ref);
    }
  });

  testWidgets('a picture address that is not mxc is not loaded', (
    tester,
  ) async {
    Object? refused;
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            BCAvatar(
              avatarUrl: '$otherUrl/a.png',
              name: 'a',
              resolveMxc: (s) =>
                  resolveMxcUrl(s, homeserver: ownUrl, userId: null),
            ),
            BCMediaImage(
              url: '$otherUrl/b.png',
              errorBuilder: (_, error, _) {
                refused = error;
                return const SizedBox.shrink();
              },
            ),
          ],
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    expect(
      tester.widget<CircleAvatar>(find.byType(CircleAvatar)).backgroundImage,
      isNull,
    );
    expect(refused, isA<NetworkImageLoadException>());
    expect(otherSaw, isEmpty);
  });
}
