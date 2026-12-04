import 'package:barechat/barechat/agent/mcp/mcp_client.dart';
import 'package:barechat/barechat/agent/hub/hub_agent_tools.dart';
import 'package:barechat/barechat/agent/hub/hub_locator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  HubLocation? loc({
    Map<String, String> env = const {'HOME': '/h', 'PATH': '/bin'},
    Set<String> dirs = const {},
    Set<String> files = const {'/bin/hubd'},
  }) => locateHub(
    environment: env,
    dirExists: dirs.contains,
    fileExists: files.contains,
    appHubDir: '/app/hub',
    node: 'n1',
  );

  test('HUBD_DIR wins when it exists', () {
    final l = loc(
      env: {'HOME': '/h', 'PATH': '/bin', 'HUBD_DIR': '/e'},
      dirs: {'/e', '/h/.hubd', '/app/hub/.git'},
    );
    expect(l!.hubDir, '/e');
    expect(l.hubdBin, '/bin/hubd');
  });

  test('missing HUBD_DIR folder falls to ~/.hubd, then app hub, then null', () {
    final env = {'HOME': '/h', 'PATH': '/bin', 'HUBD_DIR': '/gone'};
    expect(loc(env: env, dirs: {'/h/.hubd', '/app/hub/.git'})!.hubDir, '/h/.hubd');
    expect(loc(env: env, dirs: {'/app/hub/.git'})!.hubDir, '/app/hub');
    expect(loc(env: env, dirs: {'/app/hub'}), isNull);
    expect(loc(env: env), isNull);
  });

  test('missing hubd binary gives null', () {
    expect(loc(dirs: {'/h/.hubd'}, files: {}), isNull);
  });

  test('env has the four variables', () {
    final l = loc(dirs: {'/h/.hubd'})!;
    expect(l.env, {
      'HUBD_DIR': '/h/.hubd',
      'HUBD_TEAM_DIR': '/h/.hubd',
      'HUBD_NODE': 'n1',
      'HUBD_AGENT': 'barechat',
    });
  });

  group('HubAgentTools', () {
    test('failure to start is swallowed and gives no tools', () async {
      final h = HubAgentTools(
        isDesktop: () => true,
        locate: () async => const HubLocation('/d', '/b', {}),
        start: (_) async => throw StateError('no'),
      );
      expect(await h.load(), isEmpty);
    });

    test('mobile and missing hub start nothing; result loads once', () async {
      var started = 0;
      Future<McpClient> starter(HubLocation _) async {
        started++;
        throw StateError('x');
      }
      expect(
        await HubAgentTools(isDesktop: () => false, locate: () async => const HubLocation('/d', '/b', {}), start: starter).load(),
        isEmpty,
      );
      expect(await HubAgentTools(isDesktop: () => true, locate: () async => null, start: starter).load(), isEmpty);
      expect(started, 0);
      final h = HubAgentTools(isDesktop: () => true, locate: () async => const HubLocation('/d', '/b', {}), start: starter);
      await h.load();
      await h.load();
      expect(started, 1);
    });
  });
}
