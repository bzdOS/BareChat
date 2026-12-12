// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Raw outcome of one child process.
class ProcResult {
  final int exitCode;
  final String stdout;
  final String stderr;
  final bool timedOut;
  const ProcResult(this.exitCode, this.stdout, this.stderr, {this.timedOut = false});
}

/// Injected so tests use a fake. [env] is added on top of the parent
/// environment; [cwd] is always the hub folder.
typedef ProcessRunner = Future<ProcResult> Function(
  String executable,
  List<String> args, {
  required Map<String, String> env,
  required String cwd,
  required Duration timeout,
});

/// Real runner: stdin is closed at once, output is collected, and the child is
/// killed on timeout.
Future<ProcResult> runProcess(
  String executable,
  List<String> args, {
  required Map<String, String> env,
  required String cwd,
  required Duration timeout,
}) async {
  try {
    final p = await Process.start(executable, args, environment: env, workingDirectory: cwd);
    unawaited(p.stdin.close().catchError((_) {}));
    final out = p.stdout.transform(utf8.decoder).join();
    final err = p.stderr.transform(utf8.decoder).join();
    try {
      final code = await p.exitCode.timeout(timeout);
      return ProcResult(code, await out, await err);
    } on TimeoutException {
      p.kill();
      return const ProcResult(-1, '', '', timedOut: true);
    }
  } on ProcessException catch (e) {
    return ProcResult(127, '', e.message);
  }
}

/// Where everything lives. Absolute paths: a GUI app often has no PATH.
class HubConfig {
  final String hubDir;
  final String node;
  final String? hubBin;
  final String? gitBin;
  final String? bashBin;
  final String? syncScript;

  /// The git remote mesh-sync tries first (a carrier such as the mrgd helper);
  /// origin stays in the run. Null leaves the sync as it was: origin alone.
  final String? syncVia;
  // START_MRGD_CARRIER_ENV
  // purpose: Env contract passed to hub git/mesh-sync so the mrgd:// helper
  // can talk to the device homeserver transport room. Null leaves each unset.
  final String? mrgdGitHs;
  final String? mrgdGitToken;
  final String? mrgdGitRoom;
  final String? mrgdGitUser;
  final String? mrgdGitSelf;
  // END_MRGD_CARRIER_ENV
  final String author;
  const HubConfig({
    required this.hubDir,
    required this.node,
    this.hubBin,
    this.gitBin,
    this.bashBin,
    this.syncScript,
    this.syncVia,
    this.mrgdGitHs,
    this.mrgdGitToken,
    this.mrgdGitRoom,
    this.mrgdGitUser,
    this.mrgdGitSelf,
    this.author = 'barechat',
  });

  HubConfig copyWith({String? hubDir, String? node, String? hubBin, String? gitBin, String? bashBin, String? syncScript, String? syncVia, String? mrgdGitHs, String? mrgdGitToken, String? mrgdGitRoom, String? mrgdGitUser, String? mrgdGitSelf}) =>
      HubConfig(
        hubDir: hubDir ?? this.hubDir,
        node: node ?? this.node,
        hubBin: hubBin ?? this.hubBin,
        gitBin: gitBin ?? this.gitBin,
        bashBin: bashBin ?? this.bashBin,
        syncScript: syncScript ?? this.syncScript,
        syncVia: syncVia ?? this.syncVia,
        mrgdGitHs: mrgdGitHs ?? this.mrgdGitHs,
        mrgdGitToken: mrgdGitToken ?? this.mrgdGitToken,
        mrgdGitRoom: mrgdGitRoom ?? this.mrgdGitRoom,
        mrgdGitUser: mrgdGitUser ?? this.mrgdGitUser,
        mrgdGitSelf: mrgdGitSelf ?? this.mrgdGitSelf,
        author: author,
      );

  /// Names of the tools that are missing (empty when all are known).
  List<String> get missing => [
        if (hubBin == null) 'hub',
        if (gitBin == null) 'git',
      ];

  /// The three state variables, always all passed explicitly. The carrier is
  /// passed only when one is set: mesh-sync goes through it first and falls
  /// back to origin, and direct git is never switched off (rule 30.11).
  Map<String, String> get env => {
        'HUBD_DIR': hubDir,
        'HUBD_TEAM_DIR': hubDir,
        'HUBD_NODE': node,
        'HUBD_AGENT': author,
        'HUBD_SYNC_VIA': ?syncVia,
        'MRGD_GIT_HS': ?mrgdGitHs,
        'MRGD_GIT_TOKEN': ?mrgdGitToken,
        'MRGD_GIT_ROOM': ?mrgdGitRoom,
        'MRGD_GIT_USER': ?mrgdGitUser,
        'MRGD_GIT_SELF': ?mrgdGitSelf,
      };

  /// Looks for the tools in PATH and the usual install folders.
  static String? locate(String name, {Map<String, String>? environment, bool Function(String)? exists, List<String> extra = const []}) {
    final ex = exists ?? (p) => File(p).existsSync();
    final env = environment ?? Platform.environment;
    final dirs = <String>[
      ...(env['PATH'] ?? '').split(':').where((d) => d.isNotEmpty),
      '/usr/local/bin',
      if (env['HOMEBREW_PREFIX'] != null) '${env['HOMEBREW_PREFIX']}/bin',
      '/usr/bin',
      if (env['HOME'] != null) ...['${env['HOME']}/.npm-global/bin', '${env['HOME']}/.local/bin'],
      ...extra,
    ];
    for (final d in dirs) {
      if (ex('$d/$name')) return '$d/$name';
    }
    return null;
  }

  /// The package's own script, found next to the installed package.
  static String? locateSyncScript({String? hubBin, bool Function(String)? exists, Map<String, String>? environment}) {
    final ex = exists ?? (p) => File(p).existsSync();
    final env = environment ?? Platform.environment;
    final prefixes = <String>[
      if (hubBin != null) hubBin.replaceFirst(RegExp(r'/bin/[^/]+$'), ''),
      '/usr/local',
      if (env['HOMEBREW_PREFIX'] != null) env['HOMEBREW_PREFIX']!,
      '/usr',
      if (env['HOME'] != null) '${env['HOME']}/.npm-global',
    ];
    for (final p in prefixes) {
      final s = '$p/lib/node_modules/@bzdos/hubd/scripts/mesh-sync.sh';
      if (ex(s)) return s;
    }
    return null;
  }

  static HubConfig detect({required String hubDir, required String node, Map<String, String>? environment, bool Function(String)? exists}) {
    final hub = locate('hub', environment: environment, exists: exists);
    return HubConfig(
      hubDir: hubDir,
      node: node,
      hubBin: hub,
      gitBin: locate('git', environment: environment, exists: exists),
      bashBin: locate('bash', environment: environment, exists: exists),
      syncScript: locateSyncScript(hubBin: hub, exists: exists, environment: environment),
    );
  }
}

class HubTask {
  final String id, text, project, status, importance;
  const HubTask(this.id, this.text, this.project, this.status, this.importance);
}

class HubQueueRole {
  final String role;
  final int total, delivered, pending;
  const HubQueueRole(this.role, this.total, this.delivered, this.pending);
}

class HubLogEntry {
  final String ts, project, agent, kind, text;
  const HubLogEntry(this.ts, this.project, this.agent, this.kind, this.text);
}

enum HubErrorKind { notFound, timeout, failed, badOutput }

/// Typed result: [value] on success, otherwise [error] with [errorKind].
class HubResult<T> {
  final T? value;
  final HubErrorKind? errorKind;
  final String? error;
  const HubResult.ok(T this.value) : errorKind = null, error = null;
  const HubResult.err(HubErrorKind this.errorKind, String this.error) : value = null;
  bool get isOk => errorKind == null;
}

enum HubSyncKind { ok, mergeConflict, appendOnlyGuard, error }

class HubSyncOutcome {
  final HubSyncKind kind;
  final int exitCode;
  final String text;
  const HubSyncOutcome(this.kind, this.exitCode, this.text);

  static HubSyncKind classify(int code) => switch (code) {
        0 => HubSyncKind.ok,
        2 => HubSyncKind.mergeConflict,
        4 => HubSyncKind.appendOnlyGuard,
        _ => HubSyncKind.error,
      };
}

class HubRunner {
  final HubConfig config;
  final ProcessRunner run;
  final Duration timeout;
  const HubRunner(this.config, {this.run = runProcess, this.timeout = const Duration(seconds: 20)});

  Future<ProcResult> _hub(List<String> args, {Duration? t}) =>
      run(config.hubBin!, args, env: config.env, cwd: config.hubDir, timeout: t ?? timeout);

  Future<ProcResult> _git(List<String> args) =>
      run(config.gitBin!, ['-C', config.hubDir, ...args], env: config.env, cwd: config.hubDir, timeout: timeout);

  HubResult<T>? _guard<T>(ProcResult r) {
    if (r.timedOut) return HubResult.err(HubErrorKind.timeout, 'timeout');
    if (r.exitCode == 127) return HubResult.err(HubErrorKind.notFound, r.stderr);
    if (r.exitCode != 0) return HubResult.err(HubErrorKind.failed, r.stderr.trim().isEmpty ? r.stdout.trim() : r.stderr.trim());
    return null;
  }

  HubResult<T> _json<T>(ProcResult r, T Function(dynamic) f) {
    final g = _guard<T>(r);
    if (g != null) return g;
    try {
      return HubResult.ok(f(jsonDecode(r.stdout)));
    } catch (e) {
      return HubResult.err(HubErrorKind.badOutput, r.stdout.trim());
    }
  }

  bool get hubExists => Directory('${config.hubDir}/.git').existsSync();

  /// hub init, then git init / add / commit, in that order; stops at the first failure.
  Future<HubResult<void>> init() async {
    if (config.missing.isNotEmpty) return HubResult.err(HubErrorKind.notFound, config.missing.join(', '));
    try {
      Directory(config.hubDir).createSync(recursive: true);
    } catch (e) {
      return HubResult.err(HubErrorKind.failed, '$e');
    }
    final steps = <Future<ProcResult> Function()>[
      () => _hub(['init', config.hubDir]),
      () => _git(['init', '-b', 'main']),
      () => _git(['add', '-A']),
      () => _git(['commit', '-m', 'hub']),
    ];
    for (final s in steps) {
      final g = _guard<void>(await s());
      if (g != null) return g;
    }
    return const HubResult.ok(null);
  }

  /// Points the carrier remote at [url] (idempotent: add, else set-url), so
  /// mesh-sync's HUBD_SYNC_VIA can fetch through it. Origin, when there is
  /// one, is left as it is: the carrier only goes first.
  /// START_MRGD_CARRIER_REMOTE
  /// purpose: Sets the carrier remote (e.g. mrgd://) for device hub git sync.
  /// Idempotent: adds the remote if absent, otherwise updates its URL.
  Future<HubResult<void>> setCarrierRemote(String name, String url) async {
    if (config.gitBin == null) return HubResult.err(HubErrorKind.notFound, 'git');
    final add = _guard<void>(await _git(['remote', 'add', name, url]));
    if (add == null) return const HubResult.ok(null);
    return _guard<void>(await _git(['remote', 'set-url', name, url])) ?? const HubResult.ok(null);
  }
  /// END_MRGD_CARRIER_REMOTE

  Future<HubResult<List<HubTask>>> openTasks() async => _json(
        await _hub(['task', 'list', '--status', 'open', '--json']),
        (j) => [
          for (final t in (j['tasks'] as List))
            HubTask('${t['id']}', '${t['text']}', '${t['project'] ?? ''}', '${t['status'] ?? 'open'}', '${t['importance'] ?? ''}'),
        ],
      );

  /// An empty hub prints plain text ("No queue files yet") instead of JSON.
  Future<HubResult<List<HubQueueRole>>> queueStatus() async {
    final r = await _hub(['queue', 'status', '--json']);
    final g = _guard<List<HubQueueRole>>(r);
    if (g != null) return g;
    if (!r.stdout.trimLeft().startsWith('{')) return const HubResult.ok([]);
    return _json(r, (j) => [
          for (final q in (j['roles'] as List))
            HubQueueRole('${q['role']}', (q['total'] as num?)?.toInt() ?? 0, (q['delivered'] as num?)?.toInt() ?? 0, (q['pending'] as num?)?.toInt() ?? 0),
        ]);
  }

  Future<HubResult<List<HubLogEntry>>> recentLog() async => _json(
        await _hub(['log', '-n', '50', '--json']),
        (j) => [
          for (final e in (j as List)) HubLogEntry('${e['ts']}', '${e['project'] ?? ''}', '${e['agent'] ?? ''}', '${e['kind'] ?? ''}', '${e['text']}'),
        ],
      );

  /// Runs the package's mesh-sync.sh with bash; git sync is never disabled.
  Future<HubSyncOutcome> sync() async {
    final script = config.syncScript, bash = config.bashBin;
    if (script == null || bash == null) {
      return HubSyncOutcome(HubSyncKind.error, 127, 'mesh-sync.sh');
    }
    final r = await run(bash, [script], env: config.env, cwd: config.hubDir, timeout: const Duration(minutes: 2));
    if (r.timedOut) return const HubSyncOutcome(HubSyncKind.error, -1, 'timeout');
    final text = r.stderr.trim().isEmpty ? r.stdout.trim() : r.stderr.trim();
    return HubSyncOutcome(HubSyncOutcome.classify(r.exitCode), r.exitCode, text);
  }
}
