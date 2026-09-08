// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// A UI participant: drives an already-running BareChat instance over the
/// Dart VM Service, talking to the `ext.barechat.*` extensions registered
/// by `lib/barechat/features/dev_vmservice.dart` (kDebugMode-gated; not
/// touched by this harness, only called).
///
/// This is a fresh, minimal Dart re-implementation of the same JSON-RPC
/// wire protocol `scripts/devctl_vmservice.py` already speaks (getVM ->
/// isolateId -> callServiceExtension), not a port of that file — the
/// protocol is the reusable part; `devctl_vmservice.py` is a Python module
/// this Dart harness cannot import. See the harness report for the
/// alternative considered (shelling out to `devctl.py`) and why this was
/// preferred (no subprocess/text-parsing round trip, one JSON contract for
/// both API and UI participants).
///
/// The critical property this exists to enforce: finding and activating a
/// control is BY LABEL only. There is no coordinate-based API anywhere in
/// this file. If a rect is needed by a caller it comes out of
/// `ext.barechat.semantics`'s own node dump, never a screenshot.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class VmServiceError implements Exception {
  final String message;
  VmServiceError(this.message);
  @override
  String toString() => 'VmServiceError: $message';
}

/// `http://host:port/token/` -> `ws://host:port/token/ws`.
String httpToWs(String uri) {
  uri = uri.trim();
  if (uri.startsWith('ws://') || uri.startsWith('wss://')) return uri;
  String ws;
  if (uri.startsWith('http://')) {
    ws = 'ws://${uri.substring('http://'.length)}';
  } else if (uri.startsWith('https://')) {
    ws = 'wss://${uri.substring('https://'.length)}';
  } else {
    throw VmServiceError('not a VM Service URI: $uri');
  }
  if (!ws.endsWith('/')) ws += '/';
  return '${ws}ws';
}

final _uriInLogRe = RegExp(
    r'(?:A Dart VM Service|The VM service) .* is available at: (\S+)');

/// Extracts the VM Service URI from captured `flutter run`/`flutter attach`
/// stdout text.
String? findUriInText(String text) => _uriInLogRe.firstMatch(text)?.group(1);

class UiClient {
  final String wsUri;
  final String label; // participant id, for error messages / provenance
  UiClient(String httpOrWsUri, {required this.label})
      : wsUri = httpToWs(httpOrWsUri);

  Future<Map<String, Object?>> _call(String method,
      [Map<String, Object?> params = const {}]) async {
    final socket = await WebSocket.connect(wsUri)
        .timeout(const Duration(seconds: 10), onTimeout: () {
      throw VmServiceError('$label: connect to $wsUri timed out');
    });
    try {
      final responses = StreamController<Map<String, Object?>>.broadcast();
      final sub = socket.listen((raw) {
        responses.add(jsonDecode(raw as String) as Map<String, Object?>);
      });
      Future<Map<String, Object?>> rpc(String m, Map<String, Object?> p) async {
        final id = m;
        socket.add(jsonEncode(
            {'jsonrpc': '2.0', 'id': id, 'method': m, 'params': p}));
        return responses.stream
            .firstWhere((msg) => msg['id'] == id)
            .timeout(const Duration(seconds: 10), onTimeout: () {
          throw VmServiceError('$label: $m timed out waiting for a reply');
        });
      }

      final vm = await rpc('getVM', {});
      final isolates =
          ((vm['result'] as Map?)?['isolates'] as List?) ?? const [];
      if (isolates.isEmpty) {
        throw VmServiceError('$label: VM Service reports no running isolate');
      }
      final isolateId = (isolates.first as Map)['id'] as String;
      final resp =
          await rpc(method, {...params, 'isolateId': isolateId});
      if (resp.containsKey('error')) {
        final err = resp['error'] as Map;
        final detail = (err['data'] as Map?)?['details'] ?? err['message'];
        throw VmServiceError('$label: $method failed: $detail');
      }
      await sub.cancel();
      return resp['result'] as Map<String, Object?>;
    } finally {
      await socket.close();
    }
  }

  /// [DevCtl.instance.snapshot()] over the wire, synchronously — see
  /// ext.barechat.state. The VM Service framework parses the extension's
  /// `jsonEncode(...)` result string into the RPC `result` object itself
  /// (verified against scripts/devctl.py's own usage, which indexes the
  /// call() return value directly by top-level key, e.g. `state["buildId"]`
  /// with no intermediate unwrap) — so no re-decoding is needed here.
  Future<Map<String, Object?>> state() => _call('ext.barechat.state');

  /// Flutter's own semantics tree: label/value/rect/actions for every
  /// visible node with a non-empty label or value. This is the ONLY way
  /// this client looks at the screen — no screenshot, no coordinates.
  Future<List<Map<String, Object?>>> semantics() async {
    final r = await _call('ext.barechat.semantics');
    return ((r['nodes'] as List?) ?? const []).cast<Map<String, Object?>>();
  }

  /// Finds the semantics node whose label contains [labelSubstring]
  /// (case-insensitive) and invokes its tap/longPress action directly via
  /// `SemanticsOwner.performAction` — no coordinates, ever.
  Future<Map<String, Object?>> activate(String labelSubstring) =>
      _call('ext.barechat.activate', {'label': labelSubstring});
}
