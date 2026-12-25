import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AgentMcpIds;
import 'package:barechat/barechat/agent/mcp/mcp_client.dart';
import 'package:barechat/barechat/agent/mcp/mcp_config_store.dart';
import 'package:barechat/barechat/agent/mcp/mcp_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/finders.g.dart';

const _script = 'test/barechat/fixtures/fake_mcp_server.js';

/// In-memory server answering like fixtures/fake_mcp_server.js; records every
/// tools/call it receives.
class FakeMcpTransport implements McpTransport {
  final _out = StreamController<String>();
  final List<Map<String, dynamic>> calls = [];

  @override
  Stream<String> get lines => _out.stream;

  @override
  void send(String line) {
    final m = jsonDecode(line) as Map<String, dynamic>;
    if (m['id'] == null) return;
    Object result;
    switch (m['method']) {
      case 'initialize':
        result = {
          'protocolVersion': '2025-06-18',
          'capabilities': {'tools': <String, dynamic>{}},
          'serverInfo': {'name': 'fakehub', 'version': '0'},
        };
      case 'tools/list':
        result = {
          'tools': [
            {
              'name': 'hub_context',
              'description': 'Show context',
              'inputSchema': {'type': 'object'},
            },
            {
              'name': 'hub_send',
              'description': 'Send a message',
              'inputSchema': {'type': 'object'},
            },
          ],
        };
      case 'tools/call':
        final p = Map<String, dynamic>.from(m['params'] as Map);
        calls.add(p);
        result = {
          'content': [
            {'type': 'text', 'text': 'ran ${p['name']}'},
          ],
        };
      default:
        scheduleMicrotask(
          () => _out.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': m['id'],
              'error': {'code': -32601, 'message': 'no method'},
            }),
          ),
        );
        return;
    }
    scheduleMicrotask(
      () => _out.add(
        jsonEncode({'jsonrpc': '2.0', 'id': m['id'], 'result': result}),
      ),
    );
  }

  @override
  Future<void> close() async {
    if (!_out.isClosed) await _out.close();
  }
}

Future<McpClient> _connect(FakeMcpTransport t) async {
  final c = McpClient(t);
  await c.initialize();
  return c;
}

/// Pumps until [done] holds (the fake answers via microtasks).
Future<void> _settle(WidgetTester t, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await t.pump(const Duration(milliseconds: 20));
  }
}

String? _nodeSkip() {
  try {
    final r = Process.runSync(Platform.isWindows ? 'where' : 'which', ['node']);
    if (r.exitCode == 0) return null;
  } catch (_) {}
  return 'node is not on PATH';
}

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('initialize and tools/list', () async {
    final c = await _connect(FakeMcpTransport());
    expect(c.serverName, 'fakehub');
    final tools = await c.listTools();
    expect(tools.map((t) => t.name), ['hub_context', 'hub_send']);
    await c.close();
  });

  test(
    'confirmed call reaches the server and the confirm saw the exact call',
    () async {
      final fake = FakeMcpTransport();
      final c = await _connect(fake);
      McpCallRequest? seen;
      final r = await c.callTool(
        'hub_send',
        {'to': 'x'},
        confirm: (req) async {
          seen = req;
          return true;
        },
      );
      expect(r, 'ran hub_send');
      expect(seen!.toolName, 'hub_send');
      expect(seen!.arguments, {'to': 'x'});
      expect(fake.calls, [
        {
          'name': 'hub_send',
          'arguments': {'to': 'x'},
        },
      ]);
      await c.close();
    },
  );

  test('declined call sends nothing', () async {
    final fake = FakeMcpTransport();
    final c = await _connect(fake);
    await expectLater(
      c.callTool('hub_send', {}, confirm: (_) async => false),
      throwsA(isA<McpDeclined>()),
    );
    // a later round trip proves the server was alive and saw no tools/call
    await c.listTools();
    expect(fake.calls, isEmpty);
    await c.close();
  });

  test('config store keeps command and args', () async {
    await McpConfigStore.save(' hub ', 'mcp  --x');
    final c = await McpConfigStore.load();
    expect(c.command, 'hub');
    expect(c.args, ['mcp', '--x']);
  });

  testWidgets('page: tool list shown; deny sends nothing, allow sends', (
    t,
  ) async {
    final fake = FakeMcpTransport();
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: McpPage(connector: (cfg) async => fake),
      ),
    );
    await t.pumpAndSettle();
    await t.enterText(AgentMcpFinders.mcpCommandByKey, 'node');
    await t.tap(AgentMcpFinders.mcpConnectByKey);
    await _settle(
      t,
      () => AgentMcpFinders.mcpToolByKey('hub_send').evaluate().isNotEmpty,
    );
    expect(AgentMcpFinders.mcpToolByKey('hub_send'), findsOneWidget);
    expect(AgentMcpFinders.mcpToolByKey('hub_context'), findsOneWidget);

    await t.tap(AgentMcpFinders.mcpToolByKey('hub_send'));
    await t.pumpAndSettle();
    await t.tap(AgentMcpFinders.mcpArgsOkByKey);
    await t.pumpAndSettle();
    expect(AgentMcpFinders.mcpConfirmDialogByKey, findsOneWidget);
    // the dialog's buttons stay separate semantics nodes inside it
    final handle = t.ensureSemantics();
    await t.pump();
    for (final id in [
      AgentMcpIds.mcpConfirmDialog,
      AgentMcpIds.mcpConfirmNo,
      AgentMcpIds.mcpConfirmYes,
    ]) {
      expect(
        find.semantics.byPredicate(
          (n) => !n.isMergedIntoParent && n.getSemanticsData().identifier == id,
        ),
        findsOne,
        reason: id,
      );
    }
    handle.dispose();
    await t.tap(AgentMcpFinders.mcpConfirmNoByKey);
    await t.pumpAndSettle();
    expect(fake.calls, isEmpty);

    await t.tap(AgentMcpFinders.mcpToolByKey('hub_send'));
    await t.pumpAndSettle();
    await t.tap(AgentMcpFinders.mcpArgsOkByKey);
    await t.pumpAndSettle();
    await t.tap(AgentMcpFinders.mcpConfirmYesByKey);
    await _settle(t, () {
      final f = AgentMcpFinders.mcpResultByKey;
      return f.evaluate().isNotEmpty &&
          t.widget<SelectableText>(f).data == 'ran hub_send';
    });
    expect(fake.calls, hasLength(1));
    expect(
      t.widget<SelectableText>(AgentMcpFinders.mcpResultByKey).data,
      'ran hub_send',
    );
    await t.pumpWidget(const SizedBox());
  });

  test(
    'real stdio transport against the node fixture server',
    () async {
      final tmp = Directory.systemTemp.createTempSync('mcp');
      final log = File('${tmp.path}/calls.log');
      try {
        final tr = await StdioMcpTransport.start(
          'node',
          [_script],
          environment: {
            'FAKE_MCP_LOG': log.path,
            'PATH': Platform.environment['PATH'] ?? '',
          },
        );
        final c = McpClient(tr);
        await c.initialize();
        expect(c.serverName, 'fakehub');
        expect((await c.listTools()).map((t) => t.name), [
          'hub_context',
          'hub_send',
        ]);
        expect(
          await c.callTool('hub_send', {'to': 'x'}, confirm: (_) async => true),
          'ran hub_send',
        );
        expect(log.readAsLinesSync().where((l) => l.isNotEmpty), hasLength(1));
        await c.close();
      } finally {
        tmp.deleteSync(recursive: true);
      }
    },
    skip: _nodeSkip() ?? false,
  );
}
