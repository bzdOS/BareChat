// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_HTTP_PUSHER
/// purpose: Register an HTTP pusher with a Matrix homeserver.
///   Does NOT require FFI — uses direct HTTP POST to /pushers/set.
///   Uses the http package (already installed).
///   The access token comes from the Matrix backend.
// END_HTTP_PUSHER
import 'dart:convert';
import 'package:http/http.dart' as http;

/// A pusher HTTP call came back with a non-200 status. Carries the real
/// [statusCode] (not just a formatted string) so callers — specifically
/// [registerPusherWithRefresh]'s REQ-PUSH-015 retry-on-401 logic — can
/// distinguish "the access token needs refreshing" (401/M_UNKNOWN_TOKEN)
/// from any other failure without parsing exception text.
class HttpPusherException implements Exception {
  HttpPusherException(this.statusCode, this.body);
  final int statusCode;
  final String body;
  @override
  String toString() => 'Failed to register pusher: $statusCode $body';
}

/// purpose: REQ-PUSH-015 — derive the Matrix push-gateway URL for a raw
/// UnifiedPush endpoint, per the UnifiedPush project's own documented
/// "gateway discovery" convention (https://unifiedpush.org/users/gateway/):
/// a Matrix-spec-shaped push gateway lives on the *same host* as the
/// endpoint itself, at the fixed path `/_matrix/push/v1/notify` — this is
/// NOT the raw endpoint URL (that goes in the pusher's `pushkey` field
/// instead, unchanged; see [registerPusherWithRefresh]), it's a sibling
/// path on the same host that the distributor's own server exposes to
/// translate the standard Matrix push-gateway protocol into a real
/// UnifiedPush delivery.
///
/// Confirmed live against the real public ntfy.sh server (the distributor
/// this project's own on-device REQ-PUSH-015 verification used):
/// `GET https://ntfy.sh/_matrix/push/v1/notify` -> `200`, and
/// `POST https://ntfy.sh/_matrix/push/v1/notify` with body
/// `{"notification":{"devices":[{"pushkey":"<the actual endpoint
/// URL>"}]}}` -> `{"rejected":[]}`, the exact ack format Synapse's HTTP
/// pusher module expects — i.e. ntfy.sh's own server already implements
/// this gateway, keyed off whatever `pushkey` value the notify payload
/// carries. Before this fix, `data.url` was set to the raw endpoint URL
/// directly (e.g. `https://ntfy.sh/<topic>?up=1`), which this project's own
/// real Synapse instance rejected outright with `400 M_MISSING_PARAM:
/// Config Error: 'url' must have a path of '/_matrix/push/v1/notify'` —
/// meaning pusher registration could never succeed at all, on any Synapse
/// enforcing this validation, regardless of every other fix in this file.
Uri matrixGatewayUrlFor(String endpoint) {
  final uri = Uri.parse(endpoint);
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: '/_matrix/push/v1/notify',
  );
}

class HttpPusher {
  final String homeserver;
  final String accessToken;
  final http.Client _client;

  HttpPusher({
    required this.homeserver,
    required this.accessToken,
    http.Client? client,
  }) : _client = client ?? http.Client();

  /// purpose: Register or update an HTTP pusher.
  /// input:
  ///   pushKey — the UnifiedPush endpoint URL itself (the distributor's own
  ///     gateway, at [gatewayUrl], uses this to know which real endpoint to
  ///     forward the push to — see [matrixGatewayUrlFor]'s doc comment).
  ///   appId — identifier for the push distributor (e.g. "io.uniwebs.push")
  ///   appDisplayName — human-readable app name
  ///   deviceDisplayName — human-readable name for THIS device/session
  ///     (distinct from [appDisplayName] per the Matrix spec's
  ///     `POST /_matrix/client/v3/pushers/set` body — REQ-PUSH-015:
  ///     confirmed live against this project's own real Synapse homeserver
  ///     that omitting this genuinely-required field makes every pusher
  ///     registration fail outright with `400 M_MISSING_PARAM: Missing
  ///     params: ['device_display_name']` — this was never merely an
  ///     optional nicety this Synapse skipped validating).
  ///   gatewayUrl — the Matrix push-gateway URL the homeserver will POST
  ///     notifications to (see [matrixGatewayUrlFor] — NOT the same value
  ///     as [pushKey]).
  /// sideEffects: sends POST request to homeserver.
  Future<void> register({
    required String pushKey,
    required String appId,
    required String appDisplayName,
    required String deviceDisplayName,
    required String gatewayUrl,
  }) async {
    final url =
        '${homeserver.replaceAll(RegExp(r'/$'), '')}/_matrix/client/v3/pushers/set';
    final body = jsonEncode({
      'kind': 'http',
      'app_id': appId,
      'pushkey': pushKey,
      'data': {'url': gatewayUrl},
      'app_display_name': appDisplayName,
      'device_display_name': deviceDisplayName,
      'lang': 'en',
    });
    final response = await _client.post(
      Uri.parse(url),
      headers: {
        'Authorization': 'Bearer $accessToken',
        'Content-Type': 'application/json',
      },
      body: body,
    );
    if (response.statusCode != 200) {
      throw HttpPusherException(response.statusCode, response.body);
    }
  }

  /// purpose: Delete a pusher (e.g. on logout).
  Future<void> delete({required String pushKey, required String appId}) async {
    final url =
        '${homeserver.replaceAll(RegExp(r'/$'), '')}/_matrix/client/v3/pushers/set';
    final body = jsonEncode({
      'kind': 'http',
      'app_id': appId,
      'pushkey': pushKey,
      'data': {},
    });
    final response = await _client.post(
      Uri.parse(url),
      headers: {
        'Authorization': 'Bearer $accessToken',
        'Content-Type': 'application/json',
      },
      body: body,
    );
    if (response.statusCode != 200) {
      throw HttpPusherException(response.statusCode, response.body);
    }
  }
}

/// purpose: Register a pusher, retrying exactly once after refreshing the
/// access token if the homeserver reports the current one as expired (401).
///
/// REQ-PUSH-015 was verified hands-on, on a real Android device against this
/// project's own real Synapse homeserver, by registering two real accounts,
/// force-stopping the app, and sending a message from the other account.
/// That live test surfaced three separate, genuine defects in pusher
/// registration — all fixed here:
///
/// 1. The pusher's `data.url` was set to the raw UnifiedPush endpoint URL
///    directly instead of the distributor's Matrix-gateway sibling path —
///    see [matrixGatewayUrlFor]'s doc comment for the live-confirmed fix.
///    This Synapse instance rejected the old value outright with `400
///    M_MISSING_PARAM: Config Error: 'url' must have a path of
///    '/_matrix/push/v1/notify'` — meaning pusher registration could never
///    succeed at all, on any Synapse enforcing this validation.
/// 2. [HttpPusher.register] was also missing the Matrix spec's required
///    `device_display_name` field entirely (see its own doc comment) —
///    this Synapse instance rejects the request outright with `400
///    M_MISSING_PARAM` for that too.
/// 3. A session restored right after this app process was killed can carry
///    an access token already past Synapse's
///    `refreshable_access_token_lifetime` (5 minutes by default — see
///    barechat_login's doc comment in native/barechat_core/src/lib.rs) even
///    though the session itself is perfectly valid — matrix-sdk's own
///    request path (`ClientBuilder::handle_refresh_tokens()`) transparently
///    refreshes and retries on exactly this condition for every request
///    made *through* the Rust client (which is why `/sync` keeps working
///    fine across a restart), but pusher registration is a raw Dart-side
///    HTTP POST that never goes through that machinery. Observed symptom:
///    `onNewEndpoint` fires immediately on app start (the distributor
///    already has an endpoint cached from a previous run), the pusher POST
///    401s with `M_UNKNOWN_TOKEN`/"Token is not active", and — because
///    `onNewEndpoint` only fires again for a genuinely *new* UnifiedPush
///    endpoint, not on every app start — push would silently stay
///    unregistered forever afterward, with no user-visible error and no
///    automatic retry. This closes that gap the same way the Rust client
///    already handles it: on exactly a 401, force a token refresh
///    (`refreshToken`, wired to the same `barechat_refresh_access_token`
///    REQ-AUTH-013 already exposes) and retry registration once with the
///    now-current token.
///
/// [getToken] and [refreshToken] are injected (rather than reading a
/// [BareChatBackend] directly) so this can be unit-tested against a fake
/// token source and a [http.Client] test double, without a real FFI backend
/// or network — see http_pusher_test.dart.
Future<void> registerPusherWithRefresh({
  required Future<String?> Function() getToken,
  required Future<void> Function() refreshToken,
  required String homeserver,
  required String appId,
  required String appDisplayName,
  required String deviceDisplayName,
  required String endpoint,
  http.Client? client,
}) async {
  final gatewayUrl = matrixGatewayUrlFor(endpoint).toString();

  Future<void> attempt() async {
    final token = await getToken();
    if (token == null) return;
    await HttpPusher(
      homeserver: homeserver,
      accessToken: token,
      client: client,
    ).register(
      pushKey: endpoint,
      appId: appId,
      appDisplayName: appDisplayName,
      deviceDisplayName: deviceDisplayName,
      gatewayUrl: gatewayUrl,
    );
  }

  try {
    await attempt();
  } on HttpPusherException catch (e) {
    if (e.statusCode != 401) rethrow;
    await refreshToken();
    await attempt(); // a second failure propagates to the caller as-is
  }
}
