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
///   its head, so the list builds only the cards in sight.
/// intent: one entry holding a project's 120 cards costs a frame of hundreds of
///   milliseconds.
Iterable<Object?> _oneCardEach(Object? entry) {
  if (entry is! Map) return [entry];
  final data = entry['data'];
  final columns = data is Map ? data['columns'] : null;
  if (columns is! Map) return [entry];
  return [
    // The columns in the order the card widget draws them.
    for (final column in const ['open', 'closed'])
      if (columns[column] case final List<Object?> items)
        for (var i = 0; i < items.length; i++)
          {
            'type': entry['type'],
            'data': {
              'columns': {
                column: [items[i]],
              },
              'head': i == 0,
            },
          },
  ];
}
// END_HUB_VIEW_SPLIT

// START_HUB_VIEW_CALLS
/// purpose: package entries as rfw calls. `HubFallback` and names without a
///   builder are dropped, and so are null values (rfw has none).
List<ConstructorCall> _calls(Object? entries) {
  final calls = <ConstructorCall>[];
  if (entries is! List) return calls;
  for (final entry in entries.expand(_oneCardEach)) {
    if (entry is! Map) continue;
    final type = _baseContainers[entry['type']] ?? entry['type'];
    if (type is! String || !_library.widgets.containsKey(type)) continue;
    final data = entry['data'];
    final args = <String, Object?>{
      if (data is Map) ...(_withoutNulls(data) as Map<String, Object?>),
    };
    if (args['children'] is List) args['children'] = _calls(args['children']);
    if (type == 'TaskCard' || type == 'kanbanCard') {
      args['onOpen'] = const EventHandler('task', <String, Object?>{});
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
  const HubViewBoard({super.key, required this.package, this.onTask});

  @override
  State<HubViewBoard> createState() => _HubViewBoardState();
}

class _HubViewBoardState extends State<HubViewBoard> {
  final Runtime _runtime = Runtime();
  final DynamicContent _content = DynamicContent();
  int _count = 0;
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
    if (!identical(old.package, widget.package) &&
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
    final calls = _calls(widget.package['widgets']);
    _count = calls.length;
    _runtime.update(
      _viewName,
      RemoteWidgetLibrary(const <Import>[Import(_widgetsName)], [
        for (var i = 0; i < calls.length; i++)
          WidgetDeclaration('w$i', null, calls[i]),
      ]),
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
            },
          ),
        ),
      ),
    );
  }
}
