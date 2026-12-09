// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:http/http.dart' as http;

/// A fake of the native core's `barechat_agent_http_start` for the agent tests:
/// it takes the core's request JSON, performs it on [client] (a `MockClient`),
/// and answers the core's result JSON, with the core's status-to-kind rule
/// (native/barechat_core/src/agent_http.rs `status_kind`, tested there against a
/// real socket): 403 with `no_subscription_on_403` -> `no_subscription`; 401 and
/// any other 403 -> `bad_key`; other non-2xx -> `http`. Only the headers wait is
/// emulated (the idle wait is the core's). The real timeouts, the abort and the
/// connection failures are proved by the core's own tests, not here.
AgentTransport fakeCore(http.Client client) => _FakeCore(client);

class _FakeCore implements AgentTransport {
  _FakeCore(this.client);
  final http.Client client;

  @override
  Future<Map<String, dynamic>> send(
    Map<String, dynamic> request, {
    Future<void>? abort,
  }) async {
    final r = http.Request(
      request['method'] as String,
      Uri.parse(request['url'] as String),
    );
    r.headers.addAll(Map<String, String>.from(request['headers'] as Map));
    if (request['body'] != null) r.body = jsonEncode(request['body']);
    final http.Response res;
    try {
      res = await http.Response.fromStream(
        await client
            .send(r)
            .timeout(Duration(milliseconds: request['headers_timeout_ms'] as int)),
      );
    } on TimeoutException {
      return {'ok': false, 'status': null, 'body': null, 'error_kind': 'timeout', 'error_detail': 'headers'};
    } catch (_) {
      return {'ok': false, 'status': null, 'body': null, 'error_kind': 'network', 'error_detail': 'request'};
    }
    final s = res.statusCode;
    String? kind;
    if (s == 403 && request['no_subscription_on_403'] == true) {
      kind = 'no_subscription';
    } else if (s == 401 || s == 403) {
      kind = 'bad_key';
    } else if (s < 200 || s >= 300) {
      kind = 'http';
    }
    if (kind != null) {
      return {'ok': false, 'status': s, 'body': null, 'error_kind': kind, 'error_detail': 'status'};
    }
    Object? body;
    try {
      body = jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {}
    return {'ok': true, 'status': s, 'body': body, 'error_kind': null, 'error_detail': null};
  }
}
