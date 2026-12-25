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
//   a task card answers its id through `onTask`. Fetches nothing. A package with
//   kanban columns is laid out as a board (people, three columns, graph with
//   laws and journal); any other package is its entries one under another.
// END_AI_HEADER

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:rfw/rfw.dart';

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/widgets/hub/hub_widget_library.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart'
    show HubTempoLine, hubTextColor;
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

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

/// Width from which the columns of the board stand side by side.
const double hubBoardFrom = 680;

/// The height of a column's head, with a button in it or without one.
const double _headHeight = 40;

// START_HUB_BOARD_SPLIT
/// The columns of the board, left to right.
const List<String> _boardColumns = <String>['open', 'work', 'review', 'closed'];

/// purpose: the package's kanban as the board's columns: a card of the open
///   column that the plugin put in `work` (else: has a live worker or is in
///   progress) stands in the work column.
/// output: null when the package has no kanban columns; else the cards by
///   column, the other entries, and the totals the plugin counted.
_Board? _splitBoard(Object? entries, int? openCount) {
  if (entries is! List) return null;
  final cards = <String, List<Map<Object?, Object?>>>{
    for (final c in _boardColumns) c: <Map<Object?, Object?>>[],
  };
  final rest = <Object?>[];
  var found = false;
  bool? collapsed;
  int? total;
  for (final entry in entries) {
    final data = entry is Map ? entry['data'] : null;
    final columns = data is Map ? data['columns'] : null;
    if (data is! Map || columns is! Map) {
      // a graph without a single wait would hold an empty half of the board
      final bare =
          entry is Map &&
          entry['type'] == 'GraphView' &&
          data is Map &&
          (data['edges'] is! List || (data['edges'] as List).isEmpty);
      if (!bare) rest.add(entry);
      continue;
    }
    found = true;
    if (data['tasks'] case final int n) total = n;
    if (data['collapsed'] case final bool c) collapsed = c;
    for (final column in const ['open', 'closed']) {
      final items = columns[column];
      if (items is! List) continue;
      for (final item in items) {
        final card = item is Map ? item : <Object?, Object?>{'id': item};
        final review = column == 'open' && card['column'] == 'review';
        final work =
            !review &&
            column == 'open' &&
            (card['column'] == 'work' ||
                card['live'] == true ||
                card['status'] == 'in_progress');
        cards[review
                ? 'review'
                : work
                ? 'work'
                : column]!
            .add(card);
      }
    }
  }
  if (!found) return null;
  final open = cards['open']!.length, work = cards['work']!.length;
  final closed = cards['closed']!.length;
  final review = cards['review']!.length;
  int atLeast(int? known, int shown) =>
      known != null && known > shown ? known : shown;
  return _Board(cards, rest, <String, int>{
    'open': atLeast(openCount == null ? null : openCount - work - review, open),
    'work': work,
    'review': review,
    'closed': atLeast(
      total != null && openCount != null ? total - openCount : null,
      closed,
    ),
  }, collapsed);
}

class _Board {
  _Board(this.cards, this.rest, this.counts, this.collapsed);
  final Map<String, List<Map<Object?, Object?>>> cards;
  final List<Object?> rest;
  final Map<String, int> counts;

  /// What the package says about the closed column.
  final bool? collapsed;
}
// END_HUB_BOARD_SPLIT

/// A column's name and count in one line; a column too narrow for both
/// shortens the name, never the count.
class _ColumnTitle extends StatelessWidget {
  const _ColumnTitle({required this.name, required this.count});

  final String name;
  final int count;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.titleSmall;
    return LayoutBuilder(
      builder: (context, size) {
        final whole = TextPainter(
          text: TextSpan(text: '$name · $count', style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        final fits = whole.width <= size.maxWidth;
        whole.dispose();
        if (fits) return Text('$name · $count', maxLines: 1, style: style);
        final number = TextPainter(
          text: TextSpan(text: ' · $count', style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        final alone = number.width > size.maxWidth;
        number.dispose();
        // no room for the name at all: the number, smaller if it must be
        if (alone) {
          return FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text('$count', maxLines: 1, style: style),
          );
        }
        return Row(
          children: [
            Flexible(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
            Text(' · $count', maxLines: 1, style: style),
          ],
        );
      },
    );
  }
}

/// One view package on screen.
class HubViewBoard extends StatefulWidget {
  final Map<String, dynamic> package;
  final void Function(String taskId)? onTask;

  /// The room's open tasks, when counted.
  final int? openCount;

  /// Unix seconds of the last exchange that got through; null before one.
  final int? exchangedAt;

  /// The project's name and facts, for the top row of a wide board.
  final Widget? header;

  /// The new task field: a wide board opens it under the open column's head.
  final Widget? composer;
  const HubViewBoard({
    super.key,
    required this.package,
    this.onTask,
    this.openCount,
    this.exchangedAt,
    this.header,
    this.composer,
    this.composing = false,
    this.onComposing,
    this.plate,
  });

  /// Whether the new task field stands open, and its button's answer: the
  /// page keeps it, so the field outlives the board it stands in.
  final bool composing;
  final ValueChanged<bool>? onComposing;

  /// Whether the board draws the machines plate itself; without a say, it does
  /// when it has no [header].
  final bool? plate;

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

  _Board? _boardData;

  /// Declarations of the board by column and by the type of the other entries.
  final Map<String, List<int>> _slots = <String, List<int>>{};

  /// The column a narrow screen shows; null until a head was tapped.
  String? _column;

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
        old.exchangedAt != widget.exchangedAt ||
        old.plate != widget.plate ||
        (old.header == null) != (widget.header == null) ||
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
    _slots.clear();
    final board = _boardData = _splitBoard(
      widget.package['widgets'],
      widget.openCount,
    );
    final List<ConstructorCall> calls;
    if (board == null) {
      final entries = widget.package['widgets'];
      calls = _calls(
        entries is! List
            ? entries
            : [
                for (final entry in entries)
                  if (entry is! Map || entry['type'] != 'ResourceMap') entry,
              ],
        _closedShown,
        widget.openCount,
      );
    } else {
      calls = <ConstructorCall>[];
      void add(String slot, Iterable<ConstructorCall> more) {
        for (final call in more) {
          (_slots[slot] ??= <int>[]).add(calls.length);
          calls.add(call);
        }
      }

      for (final column in _boardColumns) {
        add(column, [
          for (final card in board.cards[column]!)
            ConstructorCall('TaskCard', <String, Object?>{
              ..._withoutNulls(card) as Map<String, Object?>,
              'onOpen': const EventHandler('task', <String, Object?>{}),
            }),
        ]);
      }
      for (final entry in board.rest) {
        if (entry is! Map) continue;
        var shown = entry;
        // without an exchange there is nothing to say about the machines; a
        // wide page shows them under its project list instead
        // the page places the resources itself: a column and a screen of their own
        if (entry['type'] == 'ResourceMap') continue;
        if (entry['type'] == 'MachinesPlate') {
          if (!(widget.plate ?? widget.header == null)) continue;
          final at = widget.exchangedAt;
          final data = entry['data'];
          if (at == null || data is! Map) continue;
          shown = <Object?, Object?>{
            ...entry,
            'data': <Object?, Object?>{...data, 'at': at},
          };
        }
        add('${entry['type']}', _calls([shown]));
      }
    }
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

  Widget _entry(int i) => RemoteWidget(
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
  );

  Widget _padded(int i) =>
      Padding(padding: const EdgeInsets.only(bottom: 8), child: _entry(i));

  @override
  Widget build(BuildContext context) {
    final board = _boardData;
    return Semantics(
      identifier: FleetHubIds.hubBoard,
      container: true,
      explicitChildNodes: true,
      child: board == null
          ? ListView.builder(
              padding: const EdgeInsets.all(14),
              itemCount: _count,
              itemBuilder: (context, i) => _padded(i),
            )
          : LayoutBuilder(
              builder: (context, size) => size.maxWidth >= hubBoardFrom
                  ? _wide(context, board, size.maxHeight)
                  : _narrow(context, board),
            ),
    );
  }

  bool _folded(_Board board) =>
      !(_closedShown ?? board.collapsed == false) &&
      board.counts['closed']! > 0;

  String _columnName(BuildContext context, String column) {
    final l10n = Localizations.of<L10n>(context, L10n);
    return switch (column) {
          'open' => l10n?.hubColumnOpen,
          'work' => l10n?.hubStatusInProgress,
          'review' => l10n?.hubReviewColumn,
          _ => l10n?.hubColumnDone,
        } ??
        column;
  }

  static const Map<String, String> _columnIds = <String, String>{
    'open': HubOverviewIds.columnOpen,
    'work': HubOverviewIds.columnWork,
    'review': HubOverviewIds.columnReview,
    'closed': HubOverviewIds.columnClosed,
  };

  /// purpose: blue for work under way, green for done, grey for waiting.
  Color _columnColor(BuildContext context, String column) {
    final scheme = Theme.of(context).colorScheme;
    return switch (column) {
      'work' => scheme.secondary,
      'review' => scheme.tertiary,
      'closed' => scheme.primary,
      _ => scheme.outline,
    };
  }

  /// purpose: a column's dot, name and count; the closed column folds by it.
  Widget _head(BuildContext context, _Board board, String column) {
    final closed = column == 'closed';
    final folded = closed && _folded(board);
    // one height for every head: a button in one of them must not push its
    // cards below those of the others
    final head = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _headHeight),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: _columnColor(context, column),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _ColumnTitle(
                name: _columnName(context, column),
                count: board.counts[column]!,
              ),
            ),
            if (column == 'open' && widget.composer != null)
              Semantics(
                identifier: HubOverviewIds.newTaskOpen,
                button: true,
                child: IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  tooltip: widget.composing
                      ? Localizations.of<L10n>(context, L10n)?.hubCloseField
                      : Localizations.of<L10n>(context, L10n)?.hubAddTask,
                  icon: BCIcon(widget.composing ? BCIcons.x : BCIcons.plus),
                  onPressed: () => widget.onComposing?.call(!widget.composing),
                ),
              ),
            if (closed)
              BCIcon(folded ? BCIcons.chevR : BCIcons.chevD, size: 18),
          ],
        ),
      ),
    );
    if (!closed) return head;
    return Semantics(
      identifier: HubOverviewIds.closedToggle,
      button: true,
      expanded: !folded,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _closedShown = folded),
        child: Semantics(
          label: '${_columnName(context, column)} · ${board.counts[column]}',
          excludeSemantics: true,
          child: head,
        ),
      ),
    );
  }

  /// The cards of a column and, under a column the core cut, how many it shows.
  int _length(_Board board, String column) {
    final shown = _slots[column]?.length ?? 0;
    return shown + (board.counts[column]! > shown && shown > 0 ? 1 : 0);
  }

  Widget _cardAt(BuildContext context, _Board board, String column, int i) {
    final slots = _slots[column]!;
    if (i < slots.length) return _padded(slots[i]);
    final l10n = Localizations.of<L10n>(context, L10n);
    final total = board.counts[column]!;
    return Semantics(
      identifier: HubOverviewIds.moreOpen,
      container: true,
      child: Text(
        l10n?.hubShownOf(slots.length, total) ?? '${slots.length} / $total',
      ),
    );
  }

  Widget _boardColumn(BuildContext context, _Board board, String column) {
    final folded = column == 'closed' && _folded(board);
    final box = DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(BCTokens.radiusCard),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _head(context, board, column),
          if (column == 'open' && widget.composing) ?widget.composer,
          Expanded(
            child: folded
                ? const SizedBox.shrink()
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    itemCount: _length(board, column),
                    itemBuilder: (context, i) =>
                        _cardAt(context, board, column, i),
                  ),
          ),
        ],
      ),
    );
    // the id stands only on a column that has cards on screen
    if (folded || (_slots[column]?.isEmpty ?? true)) return box;
    return Semantics(
      identifier: _columnIds[column],
      container: true,
      explicitChildNodes: true,
      child: box,
    );
  }

  List<Widget> _slot(String type) => [
    for (final i in _slots[type] ?? const <int>[]) _padded(i),
  ];

  /// The report buttons, side by side.
  List<Widget> _reports() {
    final buttons = [
      for (final type in const ['MorningReport', 'WhatsNew'])
        for (final i in _slots[type] ?? const <int>[]) _entry(i),
    ];
    return [if (buttons.isNotEmpty) Wrap(spacing: 8, children: buttons)];
  }

  static const List<String> _placed = <String>[
    'MorningReport',
    'WhatsNew',
    'TempoLine',
    'MachinesPlate',
    ..._boardColumns,
    'PresenceStrip',
    'GraphView',
    'LawsCard',
    'JournalRow',
  ];

  /// Entries that have no place of their own.
  List<Widget> _others() => [
    for (final e in _slots.entries)
      if (!_placed.contains(e.key))
        for (final i in e.value) _padded(i),
  ];

  // START_HUB_BOARD_WIDE
  /// purpose: people on top, the three columns, below them the graph with laws
  ///   and journal on its right. A short window scrolls the whole board.
  Widget _wide(BuildContext context, _Board board, double height) {
    final graph = _slot('GraphView');
    final side = [..._slot('LawsCard'), ..._slot('JournalRow'), ..._others()];
    final least = 620 * MediaQuery.textScalerOf(context).scale(1);
    return SingleChildScrollView(
      child: SizedBox(
        height: height > least ? height : least,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _topRow(context, board),
              ..._slot('PresenceStrip'),
              Expanded(
                flex: 5,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, column) in _boardColumns.indexed) ...[
                      if (i > 0) const SizedBox(width: 12),
                      Expanded(child: _boardColumn(context, board, column)),
                    ],
                  ],
                ),
              ),
              if (graph.isNotEmpty || side.isNotEmpty) ...[
                const SizedBox(height: 14),
                Expanded(
                  flex: 4,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (graph.isNotEmpty)
                        Expanded(flex: 3, child: ListView(children: graph)),
                      if (graph.isNotEmpty && side.isNotEmpty)
                        const SizedBox(width: 14),
                      if (side.isNotEmpty)
                        Expanded(flex: 2, child: ListView(children: side)),
                    ],
                  ),
                ),
              ],
              ..._slot('MachinesPlate'),
            ],
          ),
        ),
      ),
    );
  }
  // END_HUB_BOARD_WIDE

  /// purpose: the project with the two reports beside its name, its pace at
  ///   the right end of the row.
  Widget _topRow(BuildContext context, _Board board) {
    final tempo = board.rest
        .whereType<Map<Object?, Object?>>()
        .where((e) => e['type'] == 'TempoLine')
        .map((e) => e['data'])
        .whereType<Map<Object?, Object?>>()
        .firstOrNull;
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      // one line when it fits; else the buttons and the pace go under the name
      child: Wrap(
        spacing: 16,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Wrap(
            spacing: 16,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (widget.header case final header?)
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: 320 * scale),
                  child: header,
                ),
              ..._reports(),
            ],
          ),
          if (tempo != null)
            HubTempoLine(
              closed: (tempo['closed'] as num?)?.toInt() ?? 0,
              total: (tempo['total'] as num?)?.toInt() ?? 0,
              perDay: '${tempo['per_day'] ?? ''}',
              span: (tempo['span'] as num?)?.toInt() ?? 0,
              days: [
                if (tempo['days'] case final List<Object?> days)
                  for (final d in days.whereType<num>()) d.toDouble(),
              ],
              compact: true,
            ),
        ],
      ),
    );
  }

  // START_HUB_BOARD_NARROW
  /// purpose: people, a pill per column, the chosen column's cards, then graph,
  ///   laws and journal.
  Widget _narrow(BuildContext context, _Board board) {
    bool has(String c) => _slots[c]?.isNotEmpty ?? false;
    final chosen =
        _column ??
        const ['open', 'work', 'review'].where(has).firstOrNull ??
        'open';
    Widget pill(String column) {
      final chip = FilterChip(
        showCheckmark: false,
        // tight: the four columns stand in one line on a 390 wide phone
        labelPadding: const EdgeInsets.symmetric(horizontal: 2),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        selectedColor: Theme.of(context).colorScheme.secondaryContainer,
        label: Text(
          '${_columnName(context, column)} · ${board.counts[column]}',
          style: chosen == column
              ? TextStyle(
                  color: hubTextColor(
                    Theme.of(context).colorScheme.secondary,
                    Theme.of(context).colorScheme.onSurface,
                  ),
                )
              : null,
        ),
        selected: chosen == column,
        onSelected: (_) => setState(() => _column = column),
      );
      return column == 'closed'
          ? Semantics(identifier: HubOverviewIds.closedToggle, child: chip)
          : chip;
    }

    final cardList = SliverList.builder(
      itemCount: _length(board, chosen),
      itemBuilder: (context, i) => _cardAt(context, board, chosen, i),
    );
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
          sliver: SliverList.list(
            children: [
              ..._reports(),
              // one line, scrolled sideways: the cards start high on a phone
              for (final strip in _slot('PresenceStrip'))
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1200),
                    child: strip,
                  ),
                ),
              // one line; a narrower screen scrolls it sideways
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final (i, c) in _boardColumns.indexed) ...[
                      if (i > 0) const SizedBox(width: 6),
                      pill(c),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          sliver: has(chosen)
              ? SliverSemantics(
                  identifier: _columnIds[chosen],
                  container: true,
                  explicitChildNodes: true,
                  sliver: cardList,
                )
              : cardList,
        ),
        SliverPadding(
          padding: const EdgeInsets.all(14),
          sliver: SliverList.list(
            children: [
              ..._slot('GraphView'),
              ..._slot('TempoLine'),
              ..._slot('LawsCard'),
              ..._slot('JournalRow'),
              ..._others(),
              ..._slot('MachinesPlate'),
            ],
          ),
        ),
      ],
    );
  }

  // END_HUB_BOARD_NARROW
}
