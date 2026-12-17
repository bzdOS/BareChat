// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
// REQ-PUSH-015: verified live, on a real Android device against this
// project's own real Synapse homeserver, by registering two real accounts,
// force-stopping the app, and sending a message from the other account. That
// live test surfaced three separate, genuine defects in pusher registration:
//
// 1. `data.url` was set to the raw UnifiedPush endpoint URL directly instead
//    of the distributor's Matrix-gateway sibling path
//    (`https://<endpoint-host>/_matrix/push/v1/notify`) — Synapse rejected
//    the old value outright with
//    `400 M_MISSING_PARAM: Config Error: 'url' must have a path of
//    '/_matrix/push/v1/notify'`.
// 2. The request body was also missing the Matrix spec's required
//    `device_display_name` field entirely — Synapse rejected that with its
//    own `400 M_MISSING_PARAM`.
// 3. A session restored right after the app process was killed can carry an
//    access token already past Synapse's `refreshable_access_token_lifetime`
//    even though the session itself is perfectly valid.
//
// All three are now the core's: the Rust request builder derives the gateway
// URL, fills the required fields, and the core's own request path refreshes
// and retries an expired token (see native/barechat_core/src/pushers.rs and
// its cargo tests, which pin exactly these). The Dart side only says what the
// user asked to register, so these tests cover that small mapping and the
// backend fallback.
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // covers: REQ-PUSH-015
  group('httpPusherRequest (REQ-PUSH-015)', () {
    test('carries the raw endpoint as pushkey and the app identity', () {
      final request = httpPusherRequest(
        endpoint: 'https://ntfy.sh/upSM1I8VqhLs7n?up=1',
      );

      // pushkey carries the raw UnifiedPush endpoint — the distributor's own
      // gateway uses it to know which real endpoint to forward the push to.
      expect(request['pushkey'], 'https://ntfy.sh/upSM1I8VqhLs7n?up=1');
      expect(request['app_id'], 'io.uniwebs.push');
      expect(request['app_display_name'], 'BareChat');
      // Confirmed live against this project's own real Synapse instance that
      // omitting this genuinely-required field made every pusher registration
      // fail outright with `400 M_MISSING_PARAM` — pinned as a real,
      // non-empty request field, not a theoretical nicety.
      expect(request['device_display_name'], 'BareChat');
      // The Matrix shape (gateway URL, kind, lang) is the core's, not the
      // shell's: the shell never sends the raw endpoint as data.url.
      expect(request.containsKey('data'), isFalse);
      expect(request.containsKey('kind'), isFalse);
    });

    test('a caller can name a different app identity', () {
      final request = httpPusherRequest(
        endpoint: 'https://push.example/x',
        appId: 'app',
        appDisplayName: 'App',
        deviceDisplayName: 'Device',
      );

      expect(request['app_id'], 'app');
      expect(request['app_display_name'], 'App');
      expect(request['device_display_name'], 'Device');
    });
  });

  // covers: REQ-PUSH-015
  group('setPusherOf (REQ-PUSH-015)', () {
    test('a backend without a pusher API fails with UnsupportedError', () async {
      await expectLater(
        setPusherOf(_NoPusherBackend(), httpPusherRequest(endpoint: 'x')),
        throwsA(isA<UnsupportedError>()),
      );
    });

    test('a PusherSource backend receives the request', () async {
      final backend = _RecordingPusherBackend();
      final request = httpPusherRequest(endpoint: 'https://push.example/x');

      final answer = await setPusherOf(backend, request);

      expect(answer, {'ok': true});
      expect(backend.seen, request);
    });
  });
}

class _NoPusherBackend implements MatrixBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingPusherBackend implements MatrixBackend, PusherSource {
  Map<String, dynamic>? seen;

  @override
  Future<Map<String, dynamic>> setPusher(Map<String, dynamic> request) async {
    seen = request;
    return {'ok': true};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
