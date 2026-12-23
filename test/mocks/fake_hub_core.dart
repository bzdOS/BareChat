// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: test/mocks/fake_hub_core
// purpose: The core's hub exports answered in memory, in the same JSON shapes:
//   `{"ok": value}` or `{"error": text}`, the plugin's view package and actions.
// END_AI_HEADER
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/agent/hub/hub_core.dart';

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

  /// Holds `barechat_hub_join` open until completed.
  Completer<void>? joining;

  /// The status a finished join leaves behind, when set.
  Map<String, dynamic>? stateAfterJoin;

  /// Holds `barechat_hub_view` open until completed.
  Completer<void>? viewing;

  /// What the plugin's card carries beside its id and title.
  Map<String, Object?> cardFields = const {};

  /// The first join answers this error, the next one goes through.
  String? joinFailsOnce;

  HubCore core() =>
      HubCore(invoke: invoke, directory: () async => '/app-data/hub');

  int count(String symbol) => calls.where((c) => c.$1 == symbol).length;

  Future<String> invoke(String symbol, List<String> args) async {
    calls.add((symbol, args));
    await holds[symbol]?.future;
    if (symbol == 'barechat_hub_join') await joining?.future;
    if (symbol == 'barechat_hub_view') await viewing?.future;
    var error = errors[symbol];
    if (symbol == 'barechat_hub_join' && joinFailsOnce != null) {
      error = joinFailsOnce;
      joinFailsOnce = null;
    }
    if (error != null) return jsonEncode({'error': error});
    return jsonEncode({'ok': _answer(symbol, args)});
  }

  Object? _answer(String symbol, List<String> args) {
    switch (symbol) {
      case 'barechat_hub_open':
        return {'node': 'bc-fake'};
      case 'barechat_hub_rooms':
        return [
          for (final p in projects.entries)
            {
              'id': '!hub-${p.key}:hubd',
              'slug': p.key,
              'name': p.value,
              'open': ?(open[p.key] ?? _overCap(p.key)),
            },
        ];
      case 'barechat_hub_view':
        return _view(args[0]);
      case 'barechat_hub_call':
        return _call(args[0], jsonDecode(args[1]) as Map<String, dynamic>);
      case 'barechat_hub_status':
      case 'barechat_hub_sync':
        return state;
      case 'barechat_hub_join':
        return state = stateAfterJoin ?? state;
    }
    throw StateError('unknown export $symbol');
  }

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
      case 'task_list':
        return {'total': tasks.length, 'items': tasks};
    }
    return <String, Object?>{};
  }

  /// The most open cards the core puts into one view.
  static const openCap = 100;

  /// The room's open count when the view cannot hold them all: the core always
  /// counts, the stand-in says it where it matters.
  int? _overCap(String slug) {
    final n = tasks
        .where((t) => t['project'] == slug && t['closed'] == false)
        .length;
    return n > openCap ? n : null;
  }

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
            'columns': {'open': column(false), 'closed': column(true)},
          },
        },
        {'type': 'HubFallback', 'role': 'graph'},
      ],
    };
  }
}
