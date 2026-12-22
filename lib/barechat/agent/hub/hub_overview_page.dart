// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/agent/hub/hub_overview_page.dart
// purpose: The hub page: projects, the plugin's view of the chosen one, adding a
//   task, changing its status, connecting a fleet hub and the sync state.
// intent: needs no account. Everything shown comes from the core through
//   [HubCore]; the invitation is typed into one field and kept nowhere.
// END_AI_HEADER

import 'dart:async';

import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/render/hub_view.dart';
import 'package:flutter/material.dart';

/// Identity the app writes under in the hub.
const hubAppAgent = 'barechat-app';

/// From this width the projects are a side list instead of a strip.
const double _sideListFrom = 720;

class HubOverviewPage extends StatefulWidget {
  final HubCore? core;

  /// How often a joined hub is synchronised while the page is open.
  final Duration syncEvery;
  const HubOverviewPage({
    super.key,
    this.core,
    this.syncEvery = const Duration(seconds: 30),
  });

  @override
  State<HubOverviewPage> createState() => _HubOverviewPageState();
}

class _HubOverviewPageState extends State<HubOverviewPage> {
  late final HubCore _core = widget.core ?? HubCore.instance;
  final TextEditingController _title = TextEditingController();
  final TextEditingController _invite = TextEditingController();

  List<HubRoom> _rooms = const [];
  HubRoom? _room;
  Map<String, dynamic>? _view;
  HubSyncState _sync = const HubSyncState('offline');
  bool? _joined;
  bool _joining = false;
  String? _error;

  /// Why the last join failed; stays until the next attempt.
  String? _joinError;
  Timer? _syncTimer;
  Timer? _progressTimer;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _progressTimer?.cancel();
    _title.dispose();
    _invite.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final joined = await _core.isJoined();
    if (!mounted) return;
    setState(() => _joined = joined);
    await _reload();
    if (joined) {
      _keepSynced();
      await _syncNow();
    }
  }

  void _keepSynced() {
    _syncTimer?.cancel();
    _syncTimer = Timer.periodic(widget.syncEvery, (_) => _syncNow());
  }

  // START_HUB_PAGE_RELOAD
  /// purpose: rooms, the chosen room's view and the sync state from the core.
  Future<void> _reload() => _guard(() async {
    final rooms = await _core.rooms();
    final room =
        rooms.where((r) => r.id == _room?.id).firstOrNull ?? rooms.firstOrNull;
    final view = room == null ? null : await _core.view(room.id);
    final sync = await _core.status();
    if (!mounted) return;
    setState(() {
      _rooms = rooms;
      _room = room;
      _view = view;
      _sync = sync;
    });
  });
  // END_HUB_PAGE_RELOAD

  /// Runs a hub step; its failure is the line under the sync state.
  Future<bool> _guard(Future<void> Function() step) async {
    try {
      await step();
      if (mounted && _error != null) setState(() => _error = null);
      return true;
    } on HubError catch (e) {
      if (mounted) setState(() => _error = e.message);
      return false;
    }
  }

  Future<void> _syncNow() async {
    if (_joining) return;
    await _core.trySync();
    if (mounted) await _reload();
  }

  Future<void> _addTask() async {
    final title = _title.text.trim();
    final room = _room;
    if (title.isEmpty || room == null) return;
    final added = await _guard(
      () => _core.call('task_add', {'title': title, 'project': room.slug}),
    );
    if (!added || !mounted) return;
    _title.clear();
    await _reload();
  }

  // START_HUB_PAGE_STATUS
  /// purpose: a tapped card asks the new status and writes it.
  Future<void> _pickStatus(String id) async {
    final l10n = L10n.of(context);
    final status = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        children: [
          for (final (value, label) in [
            ('open', l10n.hubStatusOpen),
            ('in_progress', l10n.hubStatusInProgress),
            ('blocked', l10n.hubStatusBlocked),
            ('done', l10n.hubStatusDone),
            ('closed', l10n.hubStatusClosed),
          ])
            Semantics(
              identifier: HubOverviewIds.taskStatus,
              button: true,
              child: SimpleDialogOption(
                onPressed: () => Navigator.of(context).pop(value),
                child: Text(label),
              ),
            ),
        ],
      ),
    );
    if (status == null || !mounted) return;
    final set = await _guard(
      () => _core.call('task_set', {'id': id, 'status': status}),
    );
    if (set && mounted) await _reload();
  }
  // END_HUB_PAGE_STATUS

  // START_HUB_PAGE_JOIN
  /// purpose: join from the typed invitation, showing the load in percent.
  Future<void> _join() async {
    final invite = _invite.text.trim();
    if (invite.isEmpty || _joining) return;
    setState(() {
      _joining = true;
      _joinError = null;
      _sync = const HubSyncState('syncing');
    });
    _progressTimer = Timer.periodic(const Duration(milliseconds: 500), (
      _,
    ) async {
      try {
        final s = await _core.status();
        if (mounted && _joining) setState(() => _sync = s);
      } on HubError {
        // The join itself reports a failure.
      }
    });
    String? failure;
    try {
      await _core.join(invite);
    } on HubError catch (e) {
      failure = e.message;
    }
    _progressTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _joining = false;
      _joinError = failure;
      if (failure == null) _joined = true;
    });
    if (failure == null) {
      _invite.clear();
      _keepSynced();
    }
    await _reload();
  }
  // END_HUB_PAGE_JOIN

  void _choose(HubRoom room) {
    setState(() {
      _room = room;
      _view = null;
    });
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.agentHubOverviewTitle)),
      body: LayoutBuilder(
        builder: (context, size) {
          final wide = size.maxWidth >= _sideListFrom;
          final content = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _syncLine(context),
              if (_joined == false) _inviteRow(l10n),
              if (!wide) _projectStrip(),
              _newTaskRow(l10n),
              Expanded(child: _board()),
            ],
          );
          if (!wide) return content;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 220,
                child: ListView(
                  children: [
                    for (final r in _rooms)
                      Semantics(
                        identifier: HubOverviewIds.project,
                        child: ListTile(
                          dense: true,
                          title: Text(r.name),
                          selected: r.id == _room?.id,
                          onTap: () => _choose(r),
                        ),
                      ),
                  ],
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(child: content),
            ],
          );
        },
      ),
    );
  }

  Widget _board() {
    final view = _view;
    if (view != null) {
      return HubViewBoard(
        key: ValueKey(_room?.id),
        package: view,
        onTask: _pickStatus,
      );
    }
    if (_error != null) return const SizedBox.shrink();
    return const Center(child: CircularProgressIndicator());
  }

  // START_HUB_PAGE_SYNC_LINE
  /// purpose: the sync state, the unsent mark, the load percent and the failure.
  Widget _syncLine(BuildContext context) {
    final l10n = L10n.of(context);
    final percent = _sync.percent;
    final state = switch (_sync.state) {
      'synced' => l10n.hubSynced,
      'syncing' =>
        percent == null ? l10n.hubSyncing : l10n.hubLoadingPercent(percent),
      _ => l10n.hubOffline,
    };
    final error = _error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
          child: Semantics(
            identifier: HubOverviewIds.syncState,
            child: Text(
              _sync.unsent ? '$state · ${l10n.hubUnsent}' : state,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ),
        if (_joining)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
            child: LinearProgressIndicator(
              value: percent == null ? null : percent / 100,
            ),
          ),
        for (final line in [
          if (_joinError case final why?) l10n.hubJoinFailed(why),
          if (error != null) l10n.agentHubLoadError(error),
        ])
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
            child: Text(
              line,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    );
  }
  // END_HUB_PAGE_SYNC_LINE

  Widget _inviteRow(L10n l10n) => _fieldRow(
    fieldId: HubOverviewIds.invite,
    buttonId: HubOverviewIds.connect,
    controller: _invite,
    hint: l10n.hubInvite,
    label: l10n.hubConnect,
    icon: Icons.link,
    // The invitation holds keys: not suggested, learned or shown.
    secret: true,
    onSubmit: _joining ? null : _join,
  );

  Widget _newTaskRow(L10n l10n) => _fieldRow(
    fieldId: HubOverviewIds.newTask,
    buttonId: HubOverviewIds.addTask,
    controller: _title,
    hint: l10n.hubNewTask,
    label: l10n.hubAddTask,
    icon: Icons.add_task,
    onSubmit: _addTask,
  );

  Widget _fieldRow({
    required String fieldId,
    required String buttonId,
    required TextEditingController controller,
    required String hint,
    required String label,
    required IconData icon,
    required VoidCallback? onSubmit,
    bool secret = false,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 8, 6, 0),
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            identifier: fieldId,
            child: TextField(
              controller: controller,
              obscureText: secret,
              enableSuggestions: !secret,
              autocorrect: !secret,
              decoration: InputDecoration(hintText: hint, isDense: true),
              onSubmitted: (_) => onSubmit?.call(),
            ),
          ),
        ),
        Semantics(
          identifier: buttonId,
          button: true,
          child: IconButton(
            tooltip: label,
            icon: Icon(icon),
            onPressed: onSubmit,
          ),
        ),
      ],
    ),
  );

  Widget _projectStrip() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
    child: Row(
      children: [
        for (final r in _rooms)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Semantics(
              identifier: HubOverviewIds.project,
              child: ChoiceChip(
                label: Text(r.name),
                selected: r.id == _room?.id,
                onSelected: (_) => _choose(r),
              ),
            ),
          ),
      ],
    ),
  );
}
