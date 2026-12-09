// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The class of error behind the agent's empty list_rooms: a failure caught and
// returned as an empty collection. The model (and the user) cannot tell "there
// is nothing" from "it could not be read", so they are told there is nothing:
// "you have no chats", "no matches", "no reminders", while the cause sat in a
// log. In the agent code a handler that catches an error does not return an
// empty list or map; it throws (a ToolError for a tool) or it says so.
//
// A handler that has a reason to return an empty collection is named below,
// with the reason. A new one fails this test until it is either changed or
// named here by someone who has read the reason.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The handlers in [source] (a `catch (...) { ... }` body or a `catchError`
/// callback) that return an empty list, set or map.
List<String> emptyOnError(String source) {
  final found = <String>[];
  final empty = RegExp(r'return\s+(?:const\s+)?(?:<[^;{}]*>\s*)?(?:\[\s*\]|\{\s*\})\s*;');
  for (final m in RegExp(r'catch\s*\([^)]*\)\s*\{').allMatches(source)) {
    var depth = 1;
    var i = m.end;
    while (i < source.length && depth > 0) {
      final c = source[i];
      if (c == '{') depth++;
      if (c == '}') depth--;
      i++;
    }
    final body = source.substring(m.end, i - 1);
    if (empty.hasMatch(body)) found.add(body.trim());
  }
  for (final m in RegExp(r'(?:catchError|onError:)\s*\(?[^)=]*\)?\s*=>\s*(?:const\s+)?(?:\[\s*\]|\{\s*\})').allMatches(source)) {
    found.add(m.group(0)!);
  }
  return found;
}

/// path (under lib/barechat/agent) -> how many such handlers it may have, and why.
const _allowed = <String, (int, String)>{
  'hub/hub_agent_tools.dart': (
    1,
    'the hub tools are optional: when hubd cannot be reached the agent has no hub tools '
    '(logged), which is what the user sees too, as no hub row',
  ),
  'ui/agent_chat_view.dart': (
    1,
    'the extra (MCP/hub) tools are optional: when they cannot be loaded the chat goes on '
    'with the built-in ones (logged); a built-in tool is never dropped this way',
  ),
};

void main() {
  test('the scan itself finds what it is meant to find', () {
    expect(emptyOnError('try { x(); } catch (_) { return const []; }'), hasLength(1));
    expect(emptyOnError('try { x(); } catch (e) { log(e); return <String>[]; }'), hasLength(1));
    expect(emptyOnError('try { x(); } on A catch (e) { return {}; }'), hasLength(1));
    expect(emptyOnError('f.catchError((_) => const [])'), hasLength(1));
    expect(emptyOnError('try { x(); } catch (_) { throw const ToolError("no"); }'), isEmpty);
    expect(emptyOnError('try { x(); } catch (_) { return null; }'), isEmpty);
    expect(emptyOnError('try { x(); } catch (_) { if (a) { y(); } return const [1]; }'), isEmpty);
    expect(emptyOnError('try { x(); } catch (_) { z(); } final a = []; return [];'), isEmpty,
        reason: 'a return after the handler is not the handler\'s');
  });

  test('no handler in the agent code turns an error into an empty collection, except the named ones', () {
    final root = Directory('lib/barechat/agent');
    expect(root.existsSync(), isTrue, reason: 'run from the project root');
    final seen = <String, int>{};
    for (final f in root.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final rel = f.path.substring(root.path.length + 1);
      final n = emptyOnError(f.readAsStringSync()).length;
      if (n > 0) seen[rel] = n;
    }
    final problems = <String>[];
    seen.forEach((path, n) {
      final ok = _allowed[path]?.$1 ?? 0;
      if (n > ok) {
        problems.add('$path: $n handler(s) return an empty collection after an error, $ok allowed. '
            'Throw (a ToolError in a tool) or report the failure instead; if the empty result is '
            'right, name the file in _allowed with the reason.');
      }
    });
    _allowed.forEach((path, v) {
      if ((seen[path] ?? 0) < v.$1) {
        problems.add('$path: _allowed says ${v.$1} but ${seen[path] ?? 0} found; the handler went, drop the entry (${v.$2}).');
      }
    });
    expect(problems, isEmpty, reason: problems.join('\n'));
  });
}
