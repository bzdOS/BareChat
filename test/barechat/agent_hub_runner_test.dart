import 'dart:io';

import 'package:barechat/barechat/agent/hub/hub_runner.dart';
import 'package:flutter_test/flutter_test.dart';

// Copied from real output of a throwaway hub.
const tasksJson =
    '{"count":1,"total":1,"offset":0,"tasks":[{"id":"devnode-1","project":"demo","text":"Write the docs","importance":"normal","deadline":null,"cat":null,"tags":[],"assignee":null,"status":"open","created":"2026-12-01 06:16","by":"tester","depends_on":[],"resources":[],"_origin":{"node":"devnode","id":"devnode-1"}}]}';
const queueJson =
    '{"roles":[{"role":"dev","fanout":false,"isButton":false,"total":1,"delivered":0,"pending":1,"files":[{"file":"dev.devnode.queue.md","node":"devnode","total":1,"delivered":0,"pending":1,"bytes":58,"cursor":null,"readTo":null,"readBy":null,"readAt":null}],"readers":[],"unhandled":0,"everAcked":false}]}';
const logJson =
    '[{"ts":"2026-12-01 06:16","project":"demo","agent":"tester","kind":"task","text":"+ task #devnode-1: Write the docs","v":"0.9.91"}]';

class Call {
  final String exe;
  final List<String> args;
  final Map<String, String> env;
  final String cwd;
  Call(this.exe, this.args, this.env, this.cwd);
}

HubRunner fake(List<Call> calls, ProcResult Function(Call) reply) => HubRunner(
      const HubConfig(hubDir: '/h', node: 'n1', hubBin: '/b/hub', gitBin: '/b/git', bashBin: '/b/bash', syncScript: '/p/mesh-sync.sh'),
      run: (exe, args, {required env, required cwd, required timeout}) async {
        final c = Call(exe, args, env, cwd);
        calls.add(c);
        return reply(c);
      },
    );

void main() {
  test('env and cwd are passed explicitly; real JSON shapes parse', () async {
    final calls = <Call>[];
    final r = fake(calls, (c) {
      final a = c.args.join(' ');
      if (a.startsWith('task list')) return const ProcResult(0, tasksJson, '');
      if (a.startsWith('queue status')) return const ProcResult(0, queueJson, '');
      return const ProcResult(0, logJson, '');
    });
    final t = await r.openTasks();
    final q = await r.queueStatus();
    final l = await r.recentLog();
    expect(t.value!.single.id, 'devnode-1');
    expect(t.value!.single.text, 'Write the docs');
    expect(t.value!.single.status, 'open');
    expect(q.value!.single.pending, 1);
    expect(q.value!.single.role, 'dev');
    expect(l.value!.single.text, contains('Write the docs'));
    for (final c in calls) {
      expect(c.env['HUBD_DIR'], '/h');
      expect(c.env['HUBD_TEAM_DIR'], '/h');
      expect(c.env['HUBD_NODE'], 'n1');
      expect(c.cwd, '/h');
    }
    expect(calls[0].args, ['task', 'list', '--status', 'open', '--json']);
  });

  test('empty queue prints plain text and is an empty list', () async {
    final r = fake([], (_) => const ProcResult(0, 'No queue files yet\n', ''));
    expect((await r.queueStatus()).value, isEmpty);
  });

  test('errors are typed', () async {
    expect((await fake([], (_) => const ProcResult(-1, '', '', timedOut: true)).openTasks()).errorKind, HubErrorKind.timeout);
    expect((await fake([], (_) => const ProcResult(127, '', 'nope')).openTasks()).errorKind, HubErrorKind.notFound);
    expect((await fake([], (_) => const ProcResult(1, '', 'boom')).openTasks()).error, 'boom');
    expect((await fake([], (_) => const ProcResult(0, 'not json', '')).openTasks()).errorKind, HubErrorKind.badOutput);
  });

  test('init runs hub init then git init, add, commit in order', () async {
    final calls = <Call>[];
    final r = fake(calls, (_) => const ProcResult(0, '', ''));
    final res = await HubRunner(
      r.config.copyWith(hubDir: '${(await _tmp()).path}/hub'),
      run: (e, a, {required env, required cwd, required timeout}) async {
        calls.add(Call(e, a, env, cwd));
        return const ProcResult(0, '', '');
      },
    ).init();
    expect(res.isOk, isTrue);
    expect(calls.map((c) => '${c.exe.split('/').last} ${c.args.where((a) => !a.startsWith('/')).join(' ')}').toList(),
        ['hub init', 'git -C init -b main', 'git -C add -A', 'git -C commit -m hub']);
  });

  test('init stops at first failure', () async {
    final calls = <Call>[];
    final base = fake(calls, (_) => const ProcResult(1, '', 'bad'));
    final res = await HubRunner(base.config.copyWith(hubDir: '${(await _tmp()).path}/hub'), run: base.run).init();
    expect(res.isOk, isFalse);
    expect(calls, hasLength(1));
  });

  test('sync exit codes map to kinds and run mesh-sync.sh with env', () async {
    for (final e in {0: HubSyncKind.ok, 2: HubSyncKind.mergeConflict, 4: HubSyncKind.appendOnlyGuard, 1: HubSyncKind.error, 9: HubSyncKind.error}.entries) {
      final calls = <Call>[];
      final o = await fake(calls, (_) => ProcResult(e.key, '', 'err text')).sync();
      expect(o.kind, e.value, reason: 'exit ${e.key}');
      expect(o.exitCode, e.key);
      expect(calls.single.exe, '/b/bash');
      expect(calls.single.args, ['/p/mesh-sync.sh']);
      expect(calls.single.env['HUBD_NODE'], 'n1');
    }
    expect((await fake([], (_) => const ProcResult(9, '', 'err text')).sync()).text, 'err text');
  });

  test('missing tools are reported', () {
    final c = HubConfig.detect(hubDir: '/h', node: 'n', environment: {'PATH': ''}, exists: (_) => false);
    expect(c.missing, ['hub', 'git']);
    final d = HubConfig.detect(hubDir: '/h', node: 'n', environment: {'PATH': '/x'}, exists: (p) => p == '/x/hub' || p == '/x/git');
    expect(d.missing, isEmpty);
  });

  test('a carrier is passed to mesh-sync as HUBD_SYNC_VIA, and only when set', () async {
    final plain = <Call>[];
    await fake(plain, (_) => const ProcResult(0, '', '')).sync();
    expect(plain.single.env.containsKey('HUBD_SYNC_VIA'), isFalse);

    final calls = <Call>[];
    final r = HubRunner(
      const HubConfig(hubDir: '/h', node: 'n1', hubBin: '/b/hub', gitBin: '/b/git', bashBin: '/b/bash', syncScript: '/p/mesh-sync.sh', syncVia: 'mrgd'),
      run: (exe, args, {required env, required cwd, required timeout}) async {
        calls.add(Call(exe, args, env, cwd));
        return const ProcResult(0, '', '');
      },
    );
    final o = await r.sync();
    expect(o.kind, HubSyncKind.ok);
    expect(calls.single.args, ['/p/mesh-sync.sh']);
    expect(calls.single.env['HUBD_SYNC_VIA'], 'mrgd');
    expect(calls.single.env['HUBD_DIR'], '/h');
  });

  test('setCarrierRemote adds the remote, and sets its url when it exists', () async {
    final calls = <Call>[];
    final r = fake(calls, (_) => const ProcResult(0, '', ''));
    expect((await r.setCarrierRemote('mrgd', 'mrgd://peer/hub')).isOk, isTrue);
    expect(calls.single.args, ['-C', '/h', 'remote', 'add', 'mrgd', 'mrgd://peer/hub']);

    final calls2 = <Call>[];
    final r2 = fake(calls2, (c) => c.args.contains('add') ? const ProcResult(2, '', 'remote mrgd already exists') : const ProcResult(0, '', ''));
    expect((await r2.setCarrierRemote('mrgd', 'mrgd://other/hub')).isOk, isTrue);
    expect(calls2.map((c) => c.args.skip(2).join(' ')).toList(),
        ['remote add mrgd mrgd://other/hub', 'remote set-url mrgd mrgd://other/hub']);
    // origin is never touched
    expect(calls2.every((c) => !c.args.contains('origin')), isTrue);
  });

  test('mrgd env contract is passed to hub git calls only when set', () async {
    final plain = <Call>[];
    final r0 = fake(plain, (_) => const ProcResult(0, '', ''));
    await r0.sync();
    expect(plain.single.env.containsKey('MRGD_GIT_HS'), isFalse);
    expect(plain.single.env.containsKey('MRGD_GIT_TOKEN'), isFalse);

    final calls = <Call>[];
    final r = HubRunner(
      const HubConfig(
        hubDir: '/h',
        node: 'n1',
        hubBin: '/b/hub',
        gitBin: '/b/git',
        bashBin: '/b/bash',
        syncScript: '/p/mesh-sync.sh',
        syncVia: 'mrgd',
        mrgdGitHs: 'http://127.0.0.1:8448',
        mrgdGitToken: 'tok',
        mrgdGitRoom: 'mrgd-git-transport-n1',
        mrgdGitUser: '@u:hs',
        mrgdGitSelf: 'n1',
      ),
      run: (exe, args, {required env, required cwd, required timeout}) async {
        calls.add(Call(exe, args, env, cwd));
        return const ProcResult(0, '', '');
      },
    );
    await r.sync();
    final env = calls.single.env;
    expect(env['HUBD_SYNC_VIA'], 'mrgd');
    expect(env['MRGD_GIT_HS'], 'http://127.0.0.1:8448');
    expect(env['MRGD_GIT_TOKEN'], 'tok');
    expect(env['MRGD_GIT_ROOM'], 'mrgd-git-transport-n1');
    expect(env['MRGD_GIT_USER'], '@u:hs');
    expect(env['MRGD_GIT_SELF'], 'n1');
  });
}

Future<Directory> _tmp() async => Directory.systemTemp.createTemp('hubt');
