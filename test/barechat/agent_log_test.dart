// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The agent's log: what it writes, where, and what it never carries.
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<Map<String, Object?>> events;

  setUp(() async {
    await AgentLog.reset();
    events = [];
    AgentLog.tap = events.add;
  });
  tearDown(AgentLog.reset);

  test('an event has the time, level, area and name, then its fields', () {
    AgentLog.event('client', 'run_start', {'model': 'm', 'max_tokens': 8192});
    expect(events, hasLength(1));
    final e = events.single;
    expect(e['lvl'], 'info');
    expect(e['area'], 'client');
    expect(e['ev'], 'run_start');
    expect(e['model'], 'm');
    expect(e['max_tokens'], 8192);
    expect(DateTime.parse(e['t']! as String).isUtc, isTrue);
  });

  test('warn and error carry their level; an error keeps only the type of its cause', () {
    AgentLog.warn('store', 'odd');
    AgentLog.error('store', 'broke', cause: const FormatException('my private words'));
    expect(events[0]['lvl'], 'warn');
    expect(events[1]['lvl'], 'error');
    expect(events[1]['cause'], 'FormatException');
    expect(jsonEncode(events), isNot(contains('private words')));
  });

  test('a long string is cut, numbers and lists stay', () {
    AgentLog.event('t', 'x', {'s': 'a' * 1000, 'n': 7, 'l': ['b', 1]});
    expect((events.single['s']! as String).length, AgentLog.maxFieldChars + 1);
    expect(events.single['n'], 7);
    expect(events.single['l'], ['b', 1]);
  });

  test('usageFields keeps the numbers of a usage object, flattened, and nothing else', () {
    expect(
      AgentLog.usageFields({
        'prompt_tokens': 10,
        'completion_tokens': 4,
        'completion_tokens_details': {'reasoning_tokens': 3, 'note': 'text'},
        'x': 'y',
      }),
      {
        'prompt_tokens': 10,
        'completion_tokens': 4,
        'completion_tokens_details.reasoning_tokens': 3,
      },
    );
    expect(AgentLog.usageFields(null), isEmpty);
  });

  group('the file', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('agent_log_test'));
    tearDown(() async {
      await AgentLog.reset();
      dir.deleteSync(recursive: true);
    });

    List<Map> lines() => [
      for (final l in File('${dir.path}/${AgentLog.fileName}').readAsLinesSync())
        jsonDecode(l) as Map,
    ];

    test('lines written before the directory is known are held and written at the start', () async {
      AgentLog.event('client', 'early');
      await AgentLog.start(dir.path);
      AgentLog.event('client', 'late');
      await AgentLog.reset(); // flushes
      final names = [for (final l in lines()) l['ev']];
      expect(names, ['early', 'start', 'late']);
    });

    test('starting twice does not open a second writer', () async {
      await AgentLog.start(dir.path);
      await AgentLog.start(dir.path);
      await AgentLog.reset();
      expect([for (final l in lines()) l['ev']].where((e) => e == 'start'), hasLength(1));
    });

    test('a log over the size limit is moved aside at the start', () async {
      final f = File('${dir.path}/${AgentLog.fileName}')
        ..writeAsStringSync('x' * (AgentLog.rotateBytes + 1));
      expect(f.existsSync(), isTrue);
      await AgentLog.start(dir.path);
      await AgentLog.reset();
      expect(File('${dir.path}/${AgentLog.fileName}.1').existsSync(), isTrue);
      expect(lines().first['ev'], 'start');
    });
  });

  // The class: the agent's failures went to debugPrint, which a release build
  // does not show, so a failure left nothing to read. All of the agent code
  // reports through AgentLog.
  test('nothing in the agent code prints directly: it goes through AgentLog', () {
    final offenders = <String>[];
    for (final f in Directory('lib/barechat/agent').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart') || f.path.endsWith('agent_log.dart')) {
        continue;
      }
      final text = f.readAsStringSync();
      if (RegExp(r'\b(debugPrint|print)\(').hasMatch(text)) offenders.add(f.path);
    }
    expect(offenders, isEmpty);
  });
}
