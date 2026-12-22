// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/render/hub_view.dart';
import 'package:flutter/material.dart';

/// Names of hubd MCP tools used by the hub screens and the task button. They
/// are the same tools the agent gets (see hubdToolPolicy); no second access
/// path to the hub exists.
class HubToolNames {
  static const taskAdd = 'hub_task_add';
  static const taskList = 'hub_task_list';
  static const whatsNew = 'hub_whatsnew';
  static const presence = 'hub_presence';
}

AgentTool? findHubTool(List<AgentTool> tools, String name) {
  for (final t in tools) {
    if (t.name == name) return t;
  }
  return null;
}

/// Identity the app uses toward the hub.
const hubAppAgent = 'barechat-app';
const hubAppProject = 'barechat';

/// Creates a hub task with [text] through the agent's own hub_task_add tool.
/// Returns the new task id (or the raw reply when it has no id). Throws on error.
Future<String> addHubTask(AgentTool addTool, String text) async {
  final raw = await addTool.run({
    'project': hubAppProject,
    'text': text,
    'by': hubAppAgent,
  });
  try {
    final j = jsonDecode(raw);
    if (j is Map && j['id'] != null) return '${j['id']}';
  } catch (_) {}
  return raw;
}

/// One row of a hub list, taken from whatever JSON the tool returned.
class HubRow {
  final String title;
  final String subtitle;
  const HubRow(this.title, this.subtitle);
}

const _listKeys = [
  'tasks',
  'entries',
  'journal',
  'items',
  'agents',
  'roster',
  'rows',
  'presence',
];

/// Reads a tool reply as rows: the first list inside the JSON object (or the
/// top-level list); plain text becomes one row.
List<HubRow> parseHubRows(String raw) {
  Object? j;
  try {
    j = jsonDecode(raw);
  } catch (_) {
    return raw.trim().isEmpty ? const [] : [HubRow(raw.trim(), '')];
  }
  List? list;
  if (j is List) {
    list = j;
  } else if (j is Map) {
    for (final k in _listKeys) {
      if (j[k] is List) {
        list = j[k] as List;
        break;
      }
    }
    list ??= j.values.whereType<List>().firstOrNull;
  }
  if (list == null) return [HubRow(raw.trim(), '')];
  return [
    for (final e in list)
      if (e is Map) _rowOf(e) else HubRow('$e', ''),
  ];
}

HubRow _rowOf(Map e) {
  String? pick(List<String> ks) {
    for (final k in ks) {
      final v = e[k];
      if (v != null && '$v'.isNotEmpty) return '$v';
    }
    return null;
  }

  final title =
      pick(['text', 'title', 'summary', 'message', 'name', 'agent']) ??
      jsonEncode(e);
  final meta = [
    for (final k in [
      'id',
      'project',
      'status',
      'importance',
      'agent',
      'role',
      'kind',
      'ts',
      'node',
    ])
      if (e[k] != null && '${e[k]}'.isNotEmpty && '${e[k]}' != title) '${e[k]}',
  ];
  return HubRow(title, meta.join(' · '));
}

/// "Whole hub" screen. The local one is open tasks, recent journal, presence,
/// each tab one hubd MCP tool call with pull-to-refresh. With a Matrix account
/// the hub plugin's view replaces it once it arrives as data from the plugin
/// room ([HubPluginView]) and changes without a new build.
class HubOverviewPage extends StatelessWidget {
  final List<AgentTool> tools;
  const HubOverviewPage({super.key, required this.tools});

  // START_HUB_OVERVIEW_BUILD
  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final loggedIn = BareChatBackend().isLoggedIn;
    final tabBar = TabBar(
      tabs: [
        _tab(HubOverviewIds.localTasks, l10n.agentHubTabTasks),
        _tab(HubOverviewIds.localJournal, l10n.agentHubTabJournal),
        _tab(HubOverviewIds.localPresence, l10n.agentHubTabPresence),
      ],
    );
    final tabs = TabBarView(
      children: [
        _HubList(
          key: const ValueKey('hub_tab_tasks'),
          tool: findHubTool(tools, HubToolNames.taskList),
          args: () => {'status': 'open'},
        ),
        _HubList(
          key: const ValueKey('hub_tab_journal'),
          tool: findHubTool(tools, HubToolNames.whatsNew),
          args: () => {
            'agent': hubAppAgent,
            'since': DateTime.now()
                .toUtc()
                .subtract(const Duration(days: 2))
                .toIso8601String(),
          },
        ),
        _HubList(
          key: const ValueKey('hub_tab_presence'),
          tool: findHubTool(tools, HubToolNames.presence),
          args: () => {},
        ),
      ],
    );
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.agentHubOverviewTitle),
          bottom: loggedIn ? null : tabBar,
        ),
        body: loggedIn
            ? HubPluginView(
                local: Column(
                  children: [
                    tabBar,
                    Expanded(child: tabs),
                  ],
                ),
              )
            : tabs,
      ),
    );
  }
  // END_HUB_OVERVIEW_BUILD

  // START_HUB_OVERVIEW_TAB
  /// purpose: a tab of the local screen, found by its schema identifier.
  static Tab _tab(String id, String label) => Tab(
    child: Semantics(
      identifier: id,
      child: Text(label, softWrap: false, overflow: TextOverflow.fade),
    ),
  );
  // END_HUB_OVERVIEW_TAB
}

class _HubList extends StatefulWidget {
  final AgentTool? tool;
  final Map<String, dynamic> Function() args;
  const _HubList({super.key, required this.tool, required this.args});

  @override
  State<_HubList> createState() => _HubListState();
}

class _HubListState extends State<_HubList> with AutomaticKeepAliveClientMixin {
  late Future<List<HubRow>> _f = _load();

  @override
  bool get wantKeepAlive => true;

  Future<List<HubRow>> _load() async {
    final t = widget.tool;
    if (t == null) throw const ToolError('unavailable');
    return parseHubRows(await t.run(widget.args()));
  }

  Future<void> _refresh() async {
    final f = _load();
    setState(() => _f = f);
    try {
      await f;
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = L10n.of(context);
    return RefreshIndicator(
      onRefresh: _refresh,
      child: FutureBuilder<List<HubRow>>(
        future: _f,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            final e = snap.error;
            final msg = widget.tool == null
                ? l10n.agentHubUnavailable
                : l10n.agentHubLoadError(e is ToolError ? e.message : '$e');
            return ListView(
              children: [
                Padding(padding: const EdgeInsets.all(24), child: Text(msg)),
              ],
            );
          }
          final rows = snap.data!;
          if (rows.isEmpty) {
            return ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(l10n.agentHubEmpty),
                ),
              ],
            );
          }
          return ListView.separated(
            itemCount: rows.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (_, i) => ListTile(
              title: Text(rows[i].title),
              subtitle: rows[i].subtitle.isEmpty
                  ? null
                  : Text(rows[i].subtitle),
            ),
          );
        },
      ),
    );
  }
}
