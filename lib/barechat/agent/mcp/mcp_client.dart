// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// One tool a server announces in tools/list.
class McpTool {
  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;

  /// annotations.readOnlyHint from tools/list; false when the server says
  /// nothing.
  final bool readOnlyHint;
  const McpTool(
    this.name,
    this.description,
    this.inputSchema, {
    this.readOnlyHint = false,
  });
}

/// What the user is shown before any tools/call leaves the device.
class McpCallRequest {
  final String serverName;
  final String toolName;
  final Map<String, dynamic> arguments;
  const McpCallRequest(this.serverName, this.toolName, this.arguments);
}

/// Returns true only when the user explicitly approved the exact request.
typedef McpConfirm = Future<bool> Function(McpCallRequest request);

class McpException implements Exception {
  final String message;
  const McpException(this.message);
  @override
  String toString() => 'McpException($message)';
}

/// The user declined a tools/call; nothing was sent to the server.
class McpDeclined implements Exception {
  const McpDeclined();
}

/// A line-oriented duplex channel to an MCP server (one JSON message a line).
abstract class McpTransport {
  Stream<String> get lines;
  void send(String line);
  Future<void> close();
}

/// Stdio transport: spawns the configured command. Desktop only.
class StdioMcpTransport implements McpTransport {
  final Process _p;
  StdioMcpTransport._(this._p);

  static Future<StdioMcpTransport> start(
    String command,
    List<String> args, {
    Map<String, String>? environment,
  }) async {
    try {
      final p = await Process.start(command, args, environment: environment);
      p.stderr.drain<void>();
      return StdioMcpTransport._(p);
    } on ProcessException catch (e) {
      throw McpException('cannot start: ${e.message}');
    }
  }

  @override
  Stream<String> get lines =>
      _p.stdout.transform(utf8.decoder).transform(const LineSplitter());

  @override
  void send(String line) => _p.stdin.writeln(line);

  @override
  Future<void> close() async {
    try {
      await _p.stdin.close();
    } catch (_) {}
    _p.kill();
  }
}

/// MCP client session: initialize, tools/list, tools/call. The only way to
/// run tools/call is [callTool], which needs a confirm callback and asks it
/// first, every time.
class McpClient {
  static const protocolVersion = '2025-06-18';

  final McpTransport _t;
  final Duration timeout;
  final Map<int, Completer<Map<String, dynamic>>> _pending = {};
  int _id = 0;
  String serverName = '';
  StreamSubscription<String>? _sub;

  McpClient(this._t, {this.timeout = const Duration(seconds: 20)}) {
    _sub = _t.lines.listen(_onLine, onDone: _onDone);
  }

  void _onLine(String line) {
    if (line.trim().isEmpty) return;
    final Object? m;
    try {
      m = jsonDecode(line);
    } catch (_) {
      return;
    }
    if (m is! Map || m['id'] is! int)
      return; // notifications, requests: ignored
    _pending.remove(m['id'])?.complete(Map<String, dynamic>.from(m));
  }

  void _onDone() {
    for (final c in _pending.values) {
      c.completeError(const McpException('server closed'));
    }
    _pending.clear();
  }

  Future<Map<String, dynamic>> _request(
    String method,
    Map<String, dynamic> params,
  ) async {
    final id = ++_id;
    final c = Completer<Map<String, dynamic>>();
    _pending[id] = c;
    _t.send(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params,
      }),
    );
    final Map<String, dynamic> r;
    try {
      r = await c.future.timeout(timeout);
    } on TimeoutException {
      _pending.remove(id);
      throw McpException('$method timed out');
    }
    final err = r['error'];
    if (err is Map) throw McpException('${err['message'] ?? 'error'}');
    return Map<String, dynamic>.from((r['result'] as Map?) ?? const {});
  }

  Future<void> initialize() async {
    final r = await _request('initialize', {
      'protocolVersion': protocolVersion,
      'capabilities': <String, dynamic>{},
      'clientInfo': {'name': 'barechat', 'version': '1'},
    });
    serverName = ((r['serverInfo'] as Map?)?['name'] as String?) ?? '';
    _t.send(
      jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
    );
  }

  Future<List<McpTool>> listTools() async {
    final out = <McpTool>[];
    String? cursor;
    do {
      final r = await _request('tools/list', {'cursor': ?cursor});
      for (final t in (r['tools'] as List? ?? const [])) {
        final m = t as Map;
        out.add(
          McpTool(
            m['name'] as String,
            (m['description'] as String?) ?? '',
            Map<String, dynamic>.from((m['inputSchema'] as Map?) ?? const {}),
            readOnlyHint:
                (m['annotations'] is Map &&
                (m['annotations'] as Map)['readOnlyHint'] == true),
          ),
        );
      }
      cursor = r['nextCursor'] as String?;
    } while (cursor != null);
    return out;
  }

  /// Asks [confirm] with the exact call; sends nothing and throws
  /// [McpDeclined] unless it returns true. Returns the result text.
  Future<String> callTool(
    String name,
    Map<String, dynamic> arguments, {
    required McpConfirm confirm,
  }) async {
    final ok = await confirm(McpCallRequest(serverName, name, arguments));
    if (ok != true) throw const McpDeclined();
    final r = await _request('tools/call', {
      'name': name,
      'arguments': arguments,
    });
    final text = [
      for (final c in (r['content'] as List? ?? const []))
        if (c is Map && c['type'] == 'text') '${c['text']}',
    ].join('\n');
    if (r['isError'] == true) throw McpException(text);
    return text;
  }

  Future<void> close() async {
    await _sub?.cancel();
    await _t.close();
    _onDone();
  }
}
