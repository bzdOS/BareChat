// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// REQ-PUSH-015: verified live, on a real Android device against this
// project's own real Synapse homeserver, by registering two real accounts,
// force-stopping the app, and sending a message from the other account. That
// live test surfaced three separate, genuine defects in pusher registration:
//
// 1. `data.url` was set to the raw UnifiedPush endpoint URL directly instead
//    of the distributor's Matrix-gateway sibling path
//    (`https://<endpoint-host>/_matrix/push/v1/notify` — see
//    [matrixGatewayUrlFor]'s doc comment for the live confirmation against
//    the real ntfy.sh server) — Synapse rejected the old value outright with
//    `400 M_MISSING_PARAM: Config Error: 'url' must have a path of
//    '/_matrix/push/v1/notify'`.
// 2. The request body was also missing the Matrix spec's required
//    `device_display_name` field entirely — Synapse rejected that with its
//    own `400 M_MISSING_PARAM`.
// 3. A session restored right after the app process was killed can carry an
//    access token already past Synapse's `refreshable_access_token_lifetime`
//    (5 minutes by default) even though the session itself is perfectly
//    valid — matrix-sdk's own request path transparently refreshes and
//    retries on exactly this condition, but pusher registration is a raw
//    Dart-side HTTP POST that never went through that machinery, so a real
//    device's very first `onNewEndpoint` after a restart could 401 outright
//    and never be retried (`onNewEndpoint` only fires again for a genuinely
//    new UnifiedPush endpoint, not on every app start).
//
// These tests cover all three fixes: the gateway URL derivation, the
// request body's required fields, and [registerPusherWithRefresh]'s
// retry-exactly-once-after-refresh-on-401 behavior. The real network layer
// is mocked (package:http's MockClient); this is not itself a live device
// round trip (that verification happened by hand against a real homeserver
// and a real ntfy.sh server — see this repo's audit trail for
// REQ-PUSH-015), just proof the logic itself is correct.
import 'dart:convert';

import 'package:barechat/barechat/app/http_pusher.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  // covers: REQ-PUSH-015
  group('matrixGatewayUrlFor (REQ-PUSH-015)', () {
    test(
      'derives the fixed /_matrix/push/v1/notify path on the endpoint\'s own host',
      () {
        expect(
          matrixGatewayUrlFor('https://ntfy.sh/upSM1I8VqhLs7n?up=1').toString(),
          'https://ntfy.sh/_matrix/push/v1/notify',
        );
      },
    );

    test('preserves a non-default port and drops any existing path/query', () {
      expect(
        matrixGatewayUrlFor(
          'https://push.example.org:8443/some/topic?up=1&x=y',
        ).toString(),
        'https://push.example.org:8443/_matrix/push/v1/notify',
      );
    });

    test('preserves the scheme (http vs https)', () {
      expect(
        matrixGatewayUrlFor('http://push.example.org/topic').toString(),
        'http://push.example.org/_matrix/push/v1/notify',
      );
    });
  });

  group('HttpPusher.register', () {
    test('a 200 response completes without throwing', () async {
      final client = MockClient((request) async => http.Response('{}', 200));
      final pusher = HttpPusher(
        homeserver: 'https://example.org',
        accessToken: 'tok',
        client: client,
      );

      await expectLater(
        pusher.register(
          pushKey: 'https://push.example/x',
          appId: 'app',
          appDisplayName: 'App',
          deviceDisplayName: 'Device',
          gatewayUrl: 'https://push.example/_matrix/push/v1/notify',
        ),
        completes,
      );
    });

    test(
      'a non-200 response throws HttpPusherException carrying the real status code and body',
      () async {
        final client = MockClient(
          (request) async => http.Response(
            '{"errcode":"M_UNKNOWN_TOKEN","error":"Token is not active"}',
            401,
          ),
        );
        final pusher = HttpPusher(
          homeserver: 'https://example.org',
          accessToken: 'stale',
          client: client,
        );

        await expectLater(
          pusher.register(
            pushKey: 'https://push.example/x',
            appId: 'app',
            appDisplayName: 'App',
            deviceDisplayName: 'Device',
            gatewayUrl: 'https://push.example/_matrix/push/v1/notify',
          ),
          throwsA(
            isA<HttpPusherException>()
                .having((e) => e.statusCode, 'statusCode', 401)
                .having((e) => e.body, 'body', contains('M_UNKNOWN_TOKEN')),
          ),
        );
      },
    );

    test(
      'sends pushkey, device_display_name, and the gateway url (not the raw endpoint) as data.url',
      () async {
        Map<String, dynamic>? sentBody;
        final client = MockClient((request) async {
          sentBody = request.body.isEmpty
              ? {}
              : jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response('{}', 200);
        });
        final pusher = HttpPusher(
          homeserver: 'https://example.org',
          accessToken: 'tok',
          client: client,
        );

        await pusher.register(
          pushKey: 'https://ntfy.sh/topic?up=1',
          appId: 'io.uniwebs.push',
          appDisplayName: 'BareChat',
          deviceDisplayName: 'BareChat',
          gatewayUrl: 'https://ntfy.sh/_matrix/push/v1/notify',
        );

        // pushkey carries the raw UnifiedPush endpoint — the distributor's own
        // gateway (at data.url) uses it to know which real endpoint to
        // forward the push to.
        expect(sentBody!['pushkey'], 'https://ntfy.sh/topic?up=1');
        expect(sentBody!['app_id'], 'io.uniwebs.push');
        // REQ-PUSH-015: confirmed live against this project's own real
        // Synapse instance that omitting this genuinely-required field made
        // every pusher registration fail outright with `400 M_MISSING_PARAM`
        // — this pins it as a real, non-empty request field, not a
        // theoretical nicety that happened to be missing.
        expect(sentBody!['device_display_name'], 'BareChat');
        // REQ-PUSH-015: data.url must be the gateway's notify path, NOT the
        // raw endpoint — confirmed live that Synapse rejects the raw endpoint
        // value with `400 M_MISSING_PARAM: Config Error: 'url' must have a
        // path of '/_matrix/push/v1/notify'`.
        expect(
          sentBody!['data']['url'],
          'https://ntfy.sh/_matrix/push/v1/notify',
        );
      },
    );
  });

  // covers: REQ-PUSH-015
  group('registerPusherWithRefresh (REQ-PUSH-015)', () {
    test(
      'registers with pushkey = the raw endpoint and data.url = its derived gateway path',
      () async {
        Map<String, dynamic>? sentBody;
        final client = MockClient((request) async {
          sentBody = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response('{}', 200);
        });

        await registerPusherWithRefresh(
          getToken: () async => 'fresh-token',
          refreshToken: () async => fail('refreshToken should not be called'),
          homeserver: 'https://example.org',
          appId: 'io.uniwebs.push',
          appDisplayName: 'BareChat',
          deviceDisplayName: 'BareChat',
          endpoint: 'https://ntfy.sh/upSM1I8VqhLs7n?up=1',
          client: client,
        );

        expect(sentBody!['pushkey'], 'https://ntfy.sh/upSM1I8VqhLs7n?up=1');
        expect(
          sentBody!['data']['url'],
          'https://ntfy.sh/_matrix/push/v1/notify',
        );
      },
    );

    test(
      'succeeds on the first attempt: refreshToken is never called',
      () async {
        final client = MockClient((request) async => http.Response('{}', 200));
        var refreshCalls = 0;
        var tokenCalls = 0;

        await registerPusherWithRefresh(
          getToken: () async {
            tokenCalls++;
            return 'fresh-token';
          },
          refreshToken: () async => refreshCalls++,
          homeserver: 'https://example.org',
          appId: 'app',
          appDisplayName: 'App',
          deviceDisplayName: 'Device',
          endpoint: 'https://push.example/x',
          client: client,
        );

        expect(refreshCalls, 0);
        expect(tokenCalls, 1);
      },
    );

    test(
      'a 401 on the first attempt refreshes the token once and retries with the new one',
      () async {
        var call = 0;
        final client = MockClient((request) async {
          call++;
          // First request still carries the stale token -> 401. Second
          // request (after refreshToken ran) carries the fresh one -> 200.
          final auth = request.headers['Authorization'];
          if (call == 1) {
            expect(auth, 'Bearer stale-token');
            return http.Response('{"errcode":"M_UNKNOWN_TOKEN"}', 401);
          }
          expect(auth, 'Bearer fresh-token');
          return http.Response('{}', 200);
        });

        var refreshCalls = 0;
        var currentToken = 'stale-token';

        await registerPusherWithRefresh(
          getToken: () async => currentToken,
          refreshToken: () async {
            refreshCalls++;
            currentToken = 'fresh-token';
          },
          homeserver: 'https://example.org',
          appId: 'app',
          appDisplayName: 'App',
          deviceDisplayName: 'Device',
          endpoint: 'https://push.example/x',
          client: client,
        );

        expect(refreshCalls, 1);
        expect(
          call,
          2,
          reason: 'exactly one retry after the refresh, not a retry loop',
        );
      },
    );

    test(
      'a 401 that persists after the refresh propagates the exception (no infinite retry loop)',
      () async {
        var call = 0;
        final client = MockClient((request) async {
          call++;
          return http.Response('{"errcode":"M_UNKNOWN_TOKEN"}', 401);
        });
        var refreshCalls = 0;

        await expectLater(
          registerPusherWithRefresh(
            getToken: () async => 'always-stale',
            refreshToken: () async => refreshCalls++,
            homeserver: 'https://example.org',
            appId: 'app',
            appDisplayName: 'App',
            deviceDisplayName: 'Device',
            endpoint: 'https://push.example/x',
            client: client,
          ),
          throwsA(
            isA<HttpPusherException>().having(
              (e) => e.statusCode,
              'statusCode',
              401,
            ),
          ),
        );
        expect(
          refreshCalls,
          1,
          reason: 'refreshed exactly once, not retried forever',
        );
        expect(call, 2);
      },
    );

    test(
      'a non-401 failure is rethrown immediately without ever calling refreshToken',
      () async {
        final client = MockClient(
          (request) async => http.Response('server error', 500),
        );
        var refreshCalls = 0;

        await expectLater(
          registerPusherWithRefresh(
            getToken: () async => 'tok',
            refreshToken: () async => refreshCalls++,
            homeserver: 'https://example.org',
            appId: 'app',
            appDisplayName: 'App',
            deviceDisplayName: 'Device',
            endpoint: 'https://push.example/x',
            client: client,
          ),
          throwsA(
            isA<HttpPusherException>().having(
              (e) => e.statusCode,
              'statusCode',
              500,
            ),
          ),
        );
        expect(refreshCalls, 0);
      },
    );

    test(
      'a null token makes no network call and completes without throwing',
      () async {
        var called = false;
        final client = MockClient((request) async {
          called = true;
          return http.Response('{}', 200);
        });

        await expectLater(
          registerPusherWithRefresh(
            getToken: () async => null,
            refreshToken: () async => fail('refreshToken should not be called'),
            homeserver: 'https://example.org',
            appId: 'app',
            appDisplayName: 'App',
            deviceDisplayName: 'Device',
            endpoint: 'https://push.example/x',
            client: client,
          ),
          completes,
        );
        expect(called, isFalse);
      },
    );
  });
}
