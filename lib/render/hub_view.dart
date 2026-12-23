// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/render/hub_view.dart
// purpose: Draws a view package of the hub plugin with
//   `createHubWidgetLibrary()`.
// intent: the look of the hub comes from the plugin as data. A widget or a
//   field this build does not know is left out, the rest is drawn.
// contract: package `{"data": {...}, "widgets": [{"type", "data"?}]}`; a tap on
//   a task card answers its id through `onTask`. Fetches nothing.
// END_AI_HEADER

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:rfw/rfw.dart';

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/widgets/hub/hub_widget_library.dart';

const LibraryName _widgetsName = LibraryName(<String>['ui', 'widgets']);
const LibraryName _viewName = LibraryName(<String>['hub', 'view']);
final LocalWidgetLibrary _library = createHubWidgetLibrary();

/// The renderer's base containers are drawn by the library's own.
const Map<String, String> _baseContainers = <String, String>{
  'Column': 'HubColumn',
  'Row': 'HubRow',
};

// START_HUB_VIEW_SPLIT
/// purpose: a kanban entry as one entry per card, the first of a column with
///   its head and count, so the list builds only the cards in sight. The closed
///   column is folded to its head unless [closedShown]; a package saying
///   `collapsed: false` shows it until the head is tapped.
/// input: [openCount] the room's open tasks, so a capped column still says its
///   true number (`tasks` of the entry is every task of the room).
/// intent: one entry holding a project's 120 cards costs a frame of hundreds of
///   milliseconds.
Iterable<Object?> _oneCardEach(
  Object? entry,
  bool? closedShown,
  int? openCount,
) {
  if (entry is! Map) return [entry];
  final data = entry['data'];
  final columns = data is Map ? data['columns'] : null;
  if (columns is! Map) return [entry];
  final total = (data as Map)['tasks'];
  Map<String, Object?> one(Map<String, Object?> data) => {
    'type': entry['type'],
    'data': data,
  };
  final out = <Object?>[];
  // The columns in the order the card widget draws them.
  for (final column in const ['open', 'closed']) {
    final items = columns[column];
    if (items is! List || items.isEmpty) continue;
    final closed = column == 'closed';
    final known = !closed
        ? openCount
        : (total is int && openCount != null ? total - openCount : null);
    final count = known != null && known > items.length ? known : items.length;
    final folded = closed && !(closedShown ?? data['collapsed'] == false);
    if (folded) {
      out.add(
        one({
          'columns': {column: const <Object?>[]},
          'head': true,
          'count': count,
          'collapsed': true,
        }),
      );
      continue;
    }
    for (var i = 0; i < items.length; i++) {
      out.add(
        one({
          'columns': {
            column: [items[i]],
          },
          'head': i == 0,
          'count': count,
          if (closed) 'collapsed': false,
        }),
      );
    }
    // the core cut the column: say so under its last card
    if (count > items.length) {
      out.add(
        one({
          'columns': {column: const <Object?>[]},
          'count': count,
          'shown': items.length,
        }),
      );
    }
  }
  return out;
}
// END_HUB_VIEW_SPLIT

// START_HUB_VIEW_CALLS
/// purpose: package entries as rfw calls. `HubFallback` and names without a
///   builder are dropped, and so are null values (rfw has none).
List<ConstructorCall> _calls(
  Object? entries, [
  bool? closedShown,
  int? openCount,
]) {
  final calls = <ConstructorCall>[];
  if (entries is! List) return calls;
  for (final entry in entries.expand(
    (e) => _oneCardEach(e, closedShown, openCount),
  )) {
    if (entry is! Map) continue;
    final type = _baseContainers[entry['type']] ?? entry['type'];
    if (type is! String || !_library.widgets.containsKey(type)) continue;
    final data = entry['data'];
    final args = <String, Object?>{
      if (data is Map) ...(_withoutNulls(data) as Map<String, Object?>),
    };
    if (args['children'] is List)
      args['children'] = _calls(args['children'], closedShown, openCount);
    if (type == 'TaskCard' || type == 'kanbanCard') {
      args['onOpen'] = const EventHandler('task', <String, Object?>{});
      if (args['collapsed'] case final bool collapsed) {
        args['onToggle'] = EventHandler('closed', <String, Object?>{
          'show': collapsed,
        });
      }
    }
    calls.add(ConstructorCall(type, args));
  }
  return calls;
}

Object _withoutNulls(Object value) {
  if (value is Map) {
    return <String, Object?>{
      for (final e in value.entries)
        if (e.value != null) '${e.key}': _withoutNulls(e.value as Object),
    };
  }
  if (value is List) {
    return <Object?>[
      for (final v in value)
        if (v != null) _withoutNulls(v as Object),
    ];
  }
  return value;
}
// END_HUB_VIEW_CALLS

/// One view package on screen.
class HubViewBoard extends StatefulWidget {
  final Map<String, dynamic> package;
  final void Function(String taskId)? onTask;

  /// The room's open tasks, when counted.
  final int? openCount;
  const HubViewBoard({
    super.key,
    required this.package,
    this.onTask,
    this.openCount,
  });

  @override
  State<HubViewBoard> createState() => _HubViewBoardState();
}

class _HubViewBoardState extends State<HubViewBoard> {
  final Runtime _runtime = Runtime();
  final DynamicContent _content = DynamicContent();
  int _count = 0;

  /// The closed column as the user left it; null until the head was tapped.
  bool? _closedShown;
  String _drawn = '';

  @override
  void initState() {
    super.initState();
    _runtime.update(_widgetsName, _library);
    _load();
  }

  @override
  void didUpdateWidget(HubViewBoard old) {
    super.didUpdateWidget(old);
    if (old.openCount != widget.openCount ||
        !identical(old.package, widget.package) &&
            jsonEncode(widget.package) != _drawn) {
      _load();
    }
  }

  @override
  void dispose() {
    _runtime.dispose();
    super.dispose();
  }

  // START_HUB_VIEW_LOAD
  /// purpose: the package as an rfw library with one declaration per widget.
  void _load() {
    _drawn = jsonEncode(widget.package);
    final calls = _calls(
      widget.package['widgets'],
      _closedShown,
      widget.openCount,
    );
    _count = calls.length;
    _runtime.update(
      _viewName,
      RemoteWidgetLibrary(
        const <Import>[Import(_widgetsName)],
        [
          for (var i = 0; i < calls.length; i++)
            WidgetDeclaration('w$i', null, calls[i]),
        ],
      ),
    );
  }
  // END_HUB_VIEW_LOAD

  @override
  Widget build(BuildContext context) {
    return Semantics(
      identifier: FleetHubIds.hubBoard,
      container: true,
      explicitChildNodes: true,
      child: ListView.builder(
        padding: const EdgeInsets.all(14),
        itemCount: _count,
        itemBuilder: (context, i) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: RemoteWidget(
            runtime: _runtime,
            data: _content,
            widget: FullyQualifiedWidgetName(_viewName, 'w$i'),
            onEvent: (name, args) {
              final id = args['id'];
              if (name == 'task' && id is String) widget.onTask?.call(id);
              if (name == 'closed') {
                setState(() {
                  _closedShown = args['show'] == true;
                  _load();
                });
              }
            },
          ),
        ),
      ),
    );
  }
}
