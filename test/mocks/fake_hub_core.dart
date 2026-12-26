// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: test/mocks/fake_hub_core
// purpose: The core's hub exports answered in memory, in the same JSON shapes:
//   `{"ok": value}` or `{"error": text, "kind": word}`, the plugin's view package and actions.
// END_AI_HEADER
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/app/store_key_service.dart';

/// 32 bytes of base64, the shape the core takes.
const kFakeHubKey = 'AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA=';

/// The secure storage in memory; [error] makes every call fail, [hang] never
/// answers.
class FakeStoreKeys extends StoreKeyService {
  final stored = <String, String>{'/app-data/hub': kFakeHubKey};
  Object? error;
  bool hang = false;

  /// Keys made so far.
  int made = 0;

  Future<void> _ask() async {
    if (hang) await Completer<void>().future;
    if (error case final e?) throw e;
  }

  @override
  Future<String?> existingKeyFor(String dbPath) async {
    await _ask();
    return stored[dbPath];
  }

  @override
  Future<String> keyFor(
    String dbPath, {
    String Function(int n)? randomB64,
  }) async {
    await _ask();
    return stored.putIfAbsent(dbPath, () {
      made++;
      return kFakeHubKey;
    });
  }

  @override
  Future<void> forget(String dbPath) async {
    await _ask();
    stored.remove(dbPath);
  }
}

class FakeHub {
  /// Every export called, with its arguments.
  final calls = <(String, List<String>)>[];
  final tasks = <Map<String, Object?>>[];
  final projects = <String, String>{'home': 'Home'};

  /// Open task counts that `rooms` answers beside a project.
  final open = <String, int>{};
  Map<String, Object?> state = {'state': 'offline', 'at': null};

  /// Holds an export of this name open until completed.
  final holds = <String, Completer<void>>{};

  /// The error of one export instead of its answer.
  final errors = <String, String>{};

  /// The `kind` beside the error of an export in [errors].
  final errorKinds = <String, String>{};

  /// What `task_get` answers by task id, the card's title for one not named;
  /// null is a plugin without that action.
  Map<String, String>? fullTexts = {};

  /// Holds `barechat_hub_join` open until completed.
  Completer<void>? joining;

  /// What the status says from the moment the join is called, when set: the
  /// core has its own say while the call is still running.
  Map<String, Object?>? stateDuringJoin;

  /// The status a finished join leaves behind, when set.
  Map<String, dynamic>? stateAfterJoin;

  /// What an asked sync leaves behind, as a new attempt of a cut load does.
  Map<String, Object?>? stateAfterSync;

  /// Holds `barechat_hub_view` open until completed.
  Completer<void>? viewing;

  /// Widgets the running plugin adds to the built-in view, as a newer package
  /// from the hub does.
  List<Map<String, Object?>> packageWidgets = const [];

  /// What the plugin's `resources` answers; null is a plugin without it.
  Map<String, Object?> Function(Map<String, dynamic> query)? resources;

  /// What the plugin's card carries beside its id and title.
  Map<String, Object?> cardFields = const {};

  /// The first join answers this error, the next one goes through.
  String? joinFailsOnce;

  final keys = FakeStoreKeys();

  /// A core that takes the storage key and leaves the device key in the open.
  bool ignoresKey = false;
  bool _keyed = false;

  HubCore core({String directory = '/app-data/hub', bool noKeyring = false}) =>
      HubCore(
        invoke: invoke,
        directory: () async => directory,
        keys: keys,
        noKeyring: () => noKeyring,
        keyBudget: const Duration(seconds: 1),
      );

  int count(String symbol) => calls.where((c) => c.$1 == symbol).length;

  Future<String> invoke(String symbol, List<String> args) async {
    calls.add((symbol, args));
    await holds[symbol]?.future;
    if (symbol == 'barechat_hub_join') {
      state = stateDuringJoin ?? state;
      await joining?.future;
    }
    if (symbol == 'barechat_hub_view') await viewing?.future;
    var error = errors[symbol];
    if (symbol == 'barechat_hub_join' && joinFailsOnce != null) {
      error = joinFailsOnce;
      joinFailsOnce = null;
    }
    if (error != null) {
      return jsonEncode({'error': error, 'kind': ?errorKinds[symbol]});
    }
    return jsonEncode({'ok': _answer(symbol, args)});
  }

  Object? _answer(String symbol, List<String> args) {
    switch (symbol) {
      case 'barechat_hub_open':
        _keyed = args[1].isNotEmpty;
        return {'node': 'bc-fake'};
      case 'barechat_hub_close':
        return <String, Object?>{};
      case 'barechat_hub_rooms':
        return [
          for (final p in projects.entries)
            {
              'id': '!hub-${p.key}:hubd',
              'slug': p.key,
              'name': p.value,
              // as the core does, every room says how many are open
              'open':
                  open[p.key] ??
                  tasks
                      .where(
                        (t) => t['project'] == p.key && t['closed'] == false,
                      )
                      .length,
            },
        ];
      case 'barechat_hub_view':
        return _view(args[0]);
      case 'barechat_hub_call':
        return _call(args[0], jsonDecode(args[1]) as Map<String, dynamic>);
      case 'barechat_hub_status':
        return _status();
      case 'barechat_hub_peek':
        // What the disk holds: the same words, asked of no open hub.
        return state;
      case 'barechat_hub_sync':
        return state = stateAfterSync ?? state;
      case 'barechat_hub_join':
        return state = stateAfterJoin ?? state;
    }
    throw StateError('unknown export $symbol');
  }

  /// [state] as the core says it: a joined hub also tells how its device key
  /// lies, unless the test has said so itself.
  Map<String, Object?> _status() => {
    if (state['joined'] == true && _keyed)
      'key_storage': ignoresKey ? 'plain' : 'sealed',
    ...state,
  };

  Object _call(String action, Map<String, dynamic> args) {
    switch (action) {
      case 'task_add':
        final id = 't${tasks.length + 1}';
        tasks.add({
          'id': id,
          'title': args['title'],
          'project': args['project'] ?? 'home',
          'closed': false,
        });
        return {'id': id};
      case 'task_set':
        final task = tasks.firstWhere((t) => t['id'] == args['id']);
        task['closed'] = const {'done', 'closed'}.contains(args['status']);
        return {'id': args['id']};
      case 'task_get':
        if (fullTexts case final texts?) {
          final task = tasks.firstWhere((t) => t['id'] == args['id']);
          return {
            'id': args['id'],
            'title': texts[args['id']] ?? task['title'],
            'complete': true,
            'history': [
              {'ts': '2026-01-05 12:00', 'ev': 'add', 'by': 'dev'},
              {'ts': '2026-01-05 13:00', 'ev': 'set', 'status': 'blocked'},
            ],
          };
        }
        return <String, Object?>{};
      case 'resources':
        if (resources case final answer?) return answer(args);
      case 'task_list':
        return {'total': tasks.length, 'items': tasks};
    }
    return <String, Object?>{};
  }

  /// The most open cards the core puts into one view.
  static const openCap = 100;

  /// The columns the package describes its board with; null is a package that
  /// describes none.
  List<Map<String, Object?>>? boardColumns;

  Object _view(String roomId) {
    List<Object> column(bool closed) {
      final cards = [
        for (final t in tasks)
          if (t['closed'] == closed && roomId == '!hub-${t['project']}:hubd')
            {'id': t['id'], 'title': t['title'], ...cardFields},
      ];
      return closed ? cards : cards.take(openCap).toList();
    }

    return {
      'data': {'view': 'HubWhole'},
      'widgets': [
        {
          'type': 'TaskCard',
          'role': 'kanban',
          'data': {
            'tasks': tasks
                .where((t) => roomId == '!hub-${t['project']}:hubd')
                .length,
            'columns': {'open': column(false), 'closed': column(true)},
            if (boardColumns != null) 'board': {'columns': boardColumns},
          },
        },
        {'type': 'HubFallback', 'role': 'graph'},
        ...packageWidgets,
      ],
    };
  }
}
