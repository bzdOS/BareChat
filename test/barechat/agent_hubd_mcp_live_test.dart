import 'dart:io';

import 'package:barechat/barechat/agent/hub/hub_runner.dart';
import 'package:barechat/barechat/agent/mcp/mcp_agent_tools.dart';
import 'package:barechat/barechat/agent/mcp/mcp_client.dart';
import 'package:flutter_test/flutter_test.dart';

/// The npm global bin of the node that runs hubd is not always in PATH of the
/// test process; also look next to the running node installs.
String? _find(String name) {
  final home = Platform.environment['HOME'] ?? '';
  final extra = <String>[];
  try {
    final nvm = Directory('$home/.nvm/versions/node');
    if (nvm.existsSync()) {
      for (final d in nvm.listSync()) {
        extra.add('${d.path}/bin');
      }
    }
  } catch (_) {}
  return HubConfig.locate('hubd', extra: extra);
}

void main() {
  final hubd = _find('hubd');
  late Directory dir;
  McpClient? client;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('barechat_hubd_live_');
  });
  tearDown(() async {
    await client?.close();
    client = null;
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  test('real hubd over stdio: add a task, read it back', () async {
    // HUBD_* come only from this map, never from the inherited environment.
    final env = {
      'HUBD_DIR': dir.path,
      'HUBD_TEAM_DIR': dir.path,
      'HUBD_NODE': 'probe-node',
      'HUBD_AGENT': 'barechat',
    };
    final hub = HubConfig.locate('hub', extra: [File(hubd!).parent.path]);
    if (hub != null) {
      await Process.run(hub, ['init', dir.path], environment: env, includeParentEnvironment: false);
    }
    final proc = Map<String, String>.from(Platform.environment)
      ..removeWhere((k, _) => k.startsWith('HUBD_'))
      ..addAll(env);
    final t = await StdioMcpTransport.start(hubd, [], environment: proc);
    client = McpClient(t);
    await client!.initialize();
    final tools = await mcpAgentTools(client!, hubdToolPolicy);
    final names = tools.map((x) => x.name).toSet();
    expect(names, containsAll(['hub_task_list', 'hub_task_add']));
    expect(names, isNot(contains('hub_card_set')));
    final add = tools.firstWhere((x) => x.name == 'hub_task_add');
    await add.run({'project': 'probe', 'text': 'probe task'});
    final list = tools.firstWhere((x) => x.name == 'hub_task_list');
    final out = await list.run({});
    expect(out, contains('probe task'));
  }, skip: hubd == null ? 'hubd is not on PATH' : false);
}
