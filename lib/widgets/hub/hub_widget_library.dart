// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_HUB_WIDGET_LIBRARY
/// purpose: rfw LocalWidgetLibrary registration for hub widget vocabulary (step 1).
/// contract: library "ui.widgets", widget_set_version semver 1.0.0 (num 10000).
/// input: rfw DataSource args; events via source.handler.
/// output: LocalWidgetLibrary consumed by rfw Runtime.
/// usedBy: [lib/render/hub_view.dart, lib/render/renderer.dart (version), tests]
/// END_HUB_WIDGET_LIBRARY

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/utils.dart' show formatTimestamp;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/widgets.dart';
import 'package:rfw/rfw.dart';

import 'hub_widgets.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Semver version of the hub widget vocabulary. Single source of truth.
const String hubWidgetSetVersion = '1.1.0';

/// Derived numeric version (major*10000 + minor*100 + patch). Must match semver.
const int hubWidgetSetVersionNum = 10100;

/// rfw library name for hub widgets.
const String hubWidgetLibraryName = 'ui.widgets';

List<String> _stringList(DataSource source, List<Object> key) {
  final n = source.length(key);
  final out = <String>[];
  for (var i = 0; i < n; i++) {
    final v = source.v<String>([...key, i]);
    if (v != null) out.add(v);
  }
  return out;
}

List<double> _numList(DataSource source, List<Object> key) {
  final n = source.length(key);
  final out = <double>[];
  for (var i = 0; i < n; i++) {
    final d = source.v<double>([...key, i]);
    if (d != null) {
      out.add(d);
      continue;
    }
    final v = source.v<int>([...key, i]);
    if (v != null) out.add(v.toDouble());
  }
  return out;
}

List<Map<String, Object?>> _mapList(DataSource source, List<Object> key) {
  final n = source.length(key);
  final out = <Map<String, Object?>>[];
  for (var i = 0; i < n; i++) {
    final base = <Object>[...key, i];
    // Read known presence fields; absent = missing (no null contract).
    // A raw presence record of the hub has `agent` and `status` instead of
    // `name` and `note`.
    final name =
        source.v<String>([...base, 'name']) ??
        source.v<String>([...base, 'agent']);
    final state = source.v<String>([...base, 'state']);
    final kind = source.v<String>([...base, 'kind']);
    final hue = source.v<String>([...base, 'hue']);
    final note =
        source.v<String>([...base, 'note']) ??
        source.v<String>([...base, 'status']);
    out.add({
      'name': ?name,
      'state': ?state,
      'kind': ?kind,
      'hue': ?hue,
      'note': ?note,
    });
  }
  return out;
}

// START_HUB_LIST_SHAPES
/// purpose: the plugin publishes one entry per role: `TaskCard` with
///   `columns` of the kanban, `JournalRow` with the `entries` of the journal.
///   Each item is drawn as a card or row of its own.
/// intent: without this the single-card arguments are all absent and the page
///   shows one blank card and one blank row.
Widget _taskCard(
  BuildContext context,
  DataSource source,
  List<Object> at,
  String id,
) {
  final l10n = Localizations.of<L10n>(context, L10n);
  final priority = source.v<String>([...at, 'priority']) ?? 'normal';
  final status = source.v<String>([...at, 'status']);
  final updated =
      source.v<int>([...at, 'updated']) ??
      source.v<double>([...at, 'updated'])?.round();
  return HubTaskCard(
    id: id,
    title: source.v<String>([...at, 'title']) ?? '',
    priority: priority,
    priorityText: switch (priority) {
      'high' => l10n?.hubPriorityHigh,
      'med' => l10n?.hubPriorityMed,
      'low' => l10n?.hubPriorityLow,
      _ => null,
    },
    status: status,
    statusText: switch (status) {
      'open' || 'in_progress' || 'done' || 'closed' => null,
      'blocked' => l10n?.hubStatusBlocked,
      // A status this build has no word for is shown as it came.
      _ => status,
    },
    updated: updated == null
        ? null
        : formatTimestamp(updated * 1000, Localizations.maybeLocaleOf(context)),
    assignee: source.v<String>([...at, 'assignee']),
    dep: source.v<String>([...at, 'dep']),
    depText: switch (source.v<String>([...at, 'dep'])) {
      final dep?
          when dep.isNotEmpty && status != 'closed' && status != 'done' =>
        l10n?.hubWaits(dep),
      _ => null,
    },
    live: source.v<bool>([...at, 'live']) ?? false,
    checks: _stringList(source, [...at, 'checks']),
    onOpen: source.voidHandler(['onOpen'], <String, Object>{'id': id}),
  );
}

// START_HUB_COLUMN_HEAD
/// purpose: a column's name and how many tasks it has; a column that folds
///   (`collapsed` came) answers a tap on it.
Widget _columnHead(DataSource source, String label) {
  final count = source.v<int>(['count']);
  final words = count == null ? label : '$label · $count';
  final collapsed = source.v<bool>(['collapsed']);
  if (collapsed == null) return Text(words);
  return Semantics(
    identifier: HubOverviewIds.closedToggle,
    button: true,
    expanded: !collapsed,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: source.voidHandler(['onToggle']),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            BCIcon(collapsed ? BCIcons.chevR : BCIcons.chevD, size: 18),
            const SizedBox(width: 4),
            Flexible(child: Text(words)),
          ],
        ),
      ),
    ),
  );
}
// END_HUB_COLUMN_HEAD

Widget _kanbanCard(BuildContext context, DataSource source) {
  if (!source.isMap(['columns'])) {
    return _taskCard(
      context,
      source,
      const <Object>[],
      source.v<String>(['id']) ?? '',
    );
  }
  final l10n = Localizations.of<L10n>(context, L10n);
  final shown = source.v<int>(['shown']);
  if (shown != null) {
    final total = source.v<int>(['count']) ?? shown;
    return Semantics(
      identifier: HubOverviewIds.moreOpen,
      container: true,
      child: Text(l10n?.hubShownOf(shown, total) ?? '$shown / $total'),
    );
  }
  final columns = <Widget>[];
  for (final (column, id, label) in <(String, String, String?)>[
    ('open', HubOverviewIds.columnOpen, l10n?.hubColumnOpen),
    ('closed', HubOverviewIds.columnClosed, l10n?.hubColumnDone),
  ]) {
    final cards = <Widget>[];
    final key = <Object>['columns', column];
    for (var i = 0; i < source.length(key); i++) {
      final at = <Object>[...key, i];
      // A column item is a task id or an object with the card's arguments.
      final id = source.v<String>(at) ?? source.v<String>([...at, 'id']);
      if (id != null) cards.add(_taskCard(context, source, at, id));
    }
    final folded =
        source.isList(key) && (source.v<bool>(['collapsed']) ?? false);
    if (cards.isEmpty && !folded) continue;
    columns.add(
      Semantics(
        identifier: id,
        container: true,
        explicitChildNodes: true,
        child: HubColumn(
          gap: 8,
          children: <Widget>[
            if (source.v<bool>(['head']) ?? true)
              _columnHead(source, label ?? column),
            ...cards,
          ],
        ),
      ),
    );
  }
  return HubColumn(gap: 12, children: columns);
}

/// Unix seconds as local `dd.MM HH:mm`.
String? _stamp(DataSource source, List<Object> key) {
  final seconds = source.v<double>(key) ?? source.v<int>(key)?.toDouble();
  if (seconds == null) return null;
  final t = DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round());
  String two(int n) => '$n'.padLeft(2, '0');
  return '${two(t.day)}.${two(t.month)} ${two(t.hour)}:${two(t.minute)}';
}

/// A journal stamp as local time: unix seconds, or the hub's `yyyy-MM-dd HH:mm`
/// in UTC; anything else as it came.
String? _journalTime(BuildContext context, DataSource source, List<Object> at) {
  final locale = Localizations.maybeLocaleOf(context);
  final text = source.v<String>([...at, 'time']);
  if (text != null) {
    if (!RegExp(r'^\d{4}-\d\d-\d\d[ T]\d\d:\d\d(:\d\d)?$').hasMatch(text)) {
      return text;
    }
    final t = DateTime.tryParse('${text}Z');
    return t == null ? text : formatTimestamp(t.millisecondsSinceEpoch, locale);
  }
  final seconds =
      source.v<double>([...at, 'ts']) ??
      source.v<int>([...at, 'ts'])?.toDouble();
  return seconds == null
      ? _stamp(source, [...at, 'ts'])
      : formatTimestamp((seconds * 1000).round(), locale);
}

/// The reader's word for a kind of journal line, null for a text that is not a
/// kind of the hub. The kinds the hub keeps for itself are just entries.
String? _kindWord(L10n? l10n, String kind) => switch (kind) {
  'task' => l10n?.hubKindTask,
  'note' => l10n?.hubKindNote,
  'decision' => l10n?.hubKindDecision,
  'fact' => l10n?.hubKindFact,
  'lesson' => l10n?.hubKindLesson,
  'done' => l10n?.hubKindDone,
  'attempt' ||
  'audit' ||
  'blocked' ||
  'broken' ||
  'card' ||
  'cycle' ||
  'handoff' ||
  'need' ||
  'nobody' ||
  'reaction' ||
  'reflect' ||
  'resource' ||
  'retro' ||
  'sync' ||
  'verdict' => l10n?.hubKindOther,
  _ => null,
};

Widget _journalRows(BuildContext context, DataSource source) {
  final l10n = Localizations.of<L10n>(context, L10n);
  Widget row(List<Object> at) {
    final kind = source.v<String>([...at, 'kind']) ?? '';
    return HubJournalRow(
      kind:
          _kindWord(l10n, kind) ??
          (kind.isEmpty ? '' : l10n?.hubKindOther ?? ''),
      text: source.v<String>([...at, 'text']) ?? '',
      time: _journalTime(context, source, at),
      tone:
          source.v<String>([...at, 'tone']) ??
          switch (kind) {
            'decision' => 'blue',
            'lesson' => 'violet',
            'done' => 'acc',
            _ => 'slate',
          },
      onTap: source.voidHandler(['onTap']),
    );
  }

  if (!source.isList(['entries'])) return row(const <Object>[]);
  return HubPanel(
    icon: BCIcons.book,
    title: l10n?.hubJournalTitle ?? '',
    // the newest line first on screen, the rows in the order they came
    child: Column(
      verticalDirection: VerticalDirection.up,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (var i = 0; i < source.length(['entries']); i++)
          row(['entries', i]),
      ],
    ),
  );
}

/// The dependency graph of a package that names its tasks; an older one lists
/// its edges as `from,to` words.
Widget _graph(BuildContext context, DataSource source) {
  final l10n = Localizations.of<L10n>(context, L10n);
  var nodes = <Map<String, String>>[
    for (var i = 0; i < source.length(['items']); i++)
      if (source.v<String>(['items', i, 'id']) case final id?)
        {
          'id': id,
          'title': ?source.v<String>(['items', i, 'title']),
          'state': ?source.v<String>(['items', i, 'state']),
        },
  ];
  final edges = <(String, String)>[
    for (var i = 0; i < source.length(['edges']); i++)
      if ((
            source.v<String>(['edges', i, 'from']),
            source.v<String>(['edges', i, 'to']),
          )
          case (final from?, final to?))
        (from, to),
  ];
  // a package that names no tasks still has their ids
  if (nodes.isEmpty) {
    nodes =
        [
              for (final id in _stringList(source, ['nodes'])) {'id': id},
            ]
            .where((n) => edges.any((e) => e.$1 == n['id'] || e.$2 == n['id']))
            .toList();
  }
  if (nodes.isEmpty || edges.isEmpty) return const SizedBox.shrink();
  final critical = _stringList(source, ['critical']);
  final length = source.v<int>(['critical_path']) ?? critical.length;
  return Semantics(
    identifier: HubOverviewIds.depGraph,
    container: true,
    explicitChildNodes: true,
    child: HubPanel(
      icon: BCIcons.tree,
      title: l10n?.hubDepGraph ?? '',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (length > 0) Text(l10n?.hubCriticalPath(length) ?? '$length'),
          const SizedBox(height: 10),
          HubDepGraph(nodes: nodes, edges: edges, critical: critical),
        ],
      ),
    ),
  );
}
// END_HUB_LIST_SHAPES

/// purpose: the journal lines of a report, in the order they were read.
List<String> _digestLines(DataSource source) => [
  for (var i = 0; i < source.length(['rows']); i++)
    [
      ?source.v<String>(['rows', i, 'agent']),
      source.v<String>(['rows', i, 'text']) ?? '',
    ].join(': '),
];

/// Builds the hub LocalWidgetLibrary (`ui.widgets`).
LocalWidgetLibrary createHubWidgetLibrary() {
  return LocalWidgetLibrary(<String, LocalWidgetBuilder>{
    // TaskCard / kanbanCard
    'TaskCard': _kanbanCard,
    'kanbanCard': _kanbanCard,

    // StatusChip / attemptChip
    'StatusChip': (BuildContext context, DataSource source) {
      return HubStatusChip(
        kind: source.v<String>(['kind']) ?? 'info',
        title: source.v<String>(['title']) ?? '',
        body: source.v<String>(['body']),
        time: source.v<String>(['time']),
        onOpen: source.voidHandler(['onOpen']),
      );
    },
    'attemptChip': (BuildContext context, DataSource source) {
      return HubStatusChip(
        kind: source.v<String>(['kind']) ?? 'info',
        title: source.v<String>(['title']) ?? '',
        body: source.v<String>(['body']),
        time: source.v<String>(['time']),
        onOpen: source.voidHandler(['onOpen']),
      );
    },

    'JournalRow': _journalRows,

    'PresenceStrip': (BuildContext context, DataSource source) {
      final l10n = Localizations.of<L10n>(context, L10n);
      return HubPresenceStrip(
        title: l10n?.hubPresence,
        stateText: (state) => switch (state) {
          'working' => l10n?.hubPresenceWorking,
          'waiting' => l10n?.hubPresenceWaiting,
          _ => null,
        },
        people: _mapList(source, ['people']),
        onSelect: source.handler<void Function(String)>(['onSelect'], (
          HandlerTrigger trigger,
        ) {
          return (String name) => trigger(<String, Object>{'name': name});
        }),
      );
    },
    'PresencePill': (BuildContext context, DataSource source) {
      final name = source.v<String>(['name']) ?? '';
      return HubPresencePill(
        name: name,
        state: source.v<String>(['state']) ?? 'gone',
        kind: source.v<String>(['kind']) ?? 'agent',
        onTap: source.voidHandler(['onTap'], <String, Object>{'name': name}),
      );
    },

    'SyncChip': (BuildContext context, DataSource source) {
      return HubSyncChip(
        mode: source.v<String>(['mode']) ?? 'offline',
        text: source.v<String>(['text']),
        onTap: source.voidHandler(['onTap']),
      );
    },

    'LawsCard': (BuildContext context, DataSource source) {
      return HubLawsCard(
        title: Localizations.of<L10n>(context, L10n)?.hubLaws ?? '',
        laws: _stringList(source, ['laws']),
        onOpen: source.voidHandler(['onOpen']),
      );
    },

    'MetricSpark': (BuildContext context, DataSource source) {
      // a digest counts the journal by kind and labels each count with it
      final label = source.v<String>(['label']);
      final l10n = Localizations.of<L10n>(context, L10n);
      return Semantics(
        identifier: HubOverviewIds.metric,
        container: true,
        child: HubMetricSpark(
          values: _numList(source, ['values']),
          label: label == null ? null : _kindWord(l10n, label) ?? label,
          tone: source.v<String>(['tone']),
        ),
      );
    },

    'TempoLine': (BuildContext context, DataSource source) => HubTempoLine(
      closed: source.v<int>(['closed']) ?? 0,
      total: source.v<int>(['total']) ?? 0,
      perDay: source.v<String>(['per_day']) ?? '',
      span: source.v<int>(['span']) ?? 0,
      days: _numList(source, ['days']),
    ),

    'MachinesPlate': (BuildContext context, DataSource source) =>
        HubMachinesPlate(source.v<int>(['n']) ?? 0, source.v<int>(['at']) ?? 0),

    'ResourceMap': (BuildContext context, DataSource source) => HubResourceMap(
      graph: HubResources.fromData(<Object?, Object?>{
        'all': source.v<int>(['all']),
        'center': source.v<String>(['center']),
        'items': [
          for (var i = 0; i < source.length(['items']); i++)
            {
              'slug': source.v<String>(['items', i, 'slug']),
              'type': source.v<String>(['items', i, 'type']),
            },
        ],
        'edges': [
          for (var i = 0; i < source.length(['edges']); i++)
            {
              'from': source.v<String>(['edges', i, 'from']),
              'rel': source.v<String>(['edges', i, 'rel']),
              'to': source.v<String>(['edges', i, 'to']),
            },
        ],
      }),
    ),

    'MorningReport': (BuildContext context, DataSource source) {
      final l10n = Localizations.of<L10n>(context, L10n);
      final today = source.v<int>(['closed_today']);
      final blocked = source.v<int>(['blocked']);
      final path = source.v<int>(['critical_path']) ?? 0;
      return HubDigestButton(
        semanticsId: HubOverviewIds.morningReport,
        icon: BCIcons.sun,
        title: l10n?.hubMorningReport ?? '',
        lines: [
          if (today != null) l10n?.hubClosedToday(today) ?? '$today',
          if (blocked != null) l10n?.hubBlockedCount(blocked) ?? '$blocked',
          if (path > 1) l10n?.hubCriticalPath(path) ?? '$path',
          ..._digestLines(source),
        ],
      );
    },

    'WhatsNew': (BuildContext context, DataSource source) => HubDigestButton(
      semanticsId: HubOverviewIds.whatsNew,
      icon: BCIcons.bell,
      title: Localizations.of<L10n>(context, L10n)?.userSettingsWhatsNew ?? '',
      lines: _digestLines(source),
    ),

    'TaskStepper': (BuildContext context, DataSource source) {
      return HubTaskStepper(
        steps: _stringList(source, ['steps']),
        currentIndex: source.v<int>(['currentIndex']) ?? 0,
      );
    },

    // Containers
    'HubColumn': (BuildContext context, DataSource source) {
      return HubColumn(
        gap:
            (source.v<double>(['gap']) ??
            source.v<int>(['gap'])?.toDouble() ??
            8.0),
        children: source.childList(['children']),
      );
    },
    'HubRow': (BuildContext context, DataSource source) {
      return HubRowWrap(
        gap:
            (source.v<double>(['gap']) ??
            source.v<int>(['gap'])?.toDouble() ??
            8.0),
        children: source.childList(['children']),
      );
    },
    'HubGrid': (BuildContext context, DataSource source) {
      return HubGrid(
        columns: source.v<int>(['columns']) ?? 2,
        gap:
            (source.v<double>(['gap']) ??
            source.v<int>(['gap'])?.toDouble() ??
            8.0),
        children: source.childList(['children']),
      );
    },
    'HubList': (BuildContext context, DataSource source) {
      return HubList(
        gap:
            (source.v<double>(['gap']) ??
            source.v<int>(['gap'])?.toDouble() ??
            8.0),
        children: source.childList(['children']),
      );
    },
    'KanbanColumn': (BuildContext context, DataSource source) {
      final title = source.v<String>(['title']) ?? '';
      final count = source.v<int>(['count']) ?? 0;
      final tasks = _stringList(source, ['tasks']);
      return HubColumn(
        children: [
          // Header with title and count
          HubRowWrap(children: [Text(title), Text('($count)')]),
          // Task items
          ...tasks.map(
            (taskId) => HubTaskCard(
              id: taskId,
              title: '',
              priority: 'normal',
              onOpen: () {},
            ),
          ),
        ],
      );
    },
    'GraphView': _graph,
  });
}
