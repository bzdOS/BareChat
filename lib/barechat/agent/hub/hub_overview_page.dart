// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/agent/hub/hub_overview_page.dart
// purpose: The hub page: projects, the chosen one's name and counts, the
//   plugin's view of it, adding a task, changing its status; connecting a fleet
//   hub and the sync state in the header.
// intent: needs no account. Everything shown comes from the core through
//   [HubCore]; the invitation is typed into one field and kept nowhere.
// END_AI_HEADER

import 'dart:async';

import 'package:barechat/barechat/agent/hub/hub_connect_code.dart';
import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/agent/hub/hub_failure.dart';
import 'package:barechat/barechat/agent/hub/hub_nav.dart';
import 'package:barechat/barechat/agent/hub/hub_project_list.dart';
import 'package:barechat/barechat/agent/hub/hub_resources_page.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/utils.dart' show formatTimestamp;
import 'package:barechat/config/themes.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/render/hub_view.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart'
    show HubMachinesPlate, HubResourceMap, HubResources, hubTextColor;
import 'package:flutter/material.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Identity the app writes under in the hub.
const hubAppAgent = 'barechat-app';

/// After the hub is opened the core loads the plugin the hub carries on a
/// thread of its own; this is how often and how long the page asks whether it
/// has taken over.
const _pluginAsk = Duration(milliseconds: 500);
const _pluginAsks = 20;

/// How often a first load under way is asked about.
const _loadAsk = Duration(milliseconds: 500);

/// From this width the projects are a side list instead of a strip.
const double _sideListFrom = 720;

/// More projects than this: a narrow screen shows one line that opens the list
/// instead of a strip of chips.
const _stripUpTo = 6;

/// More projects than this: the side list has a filter.
const _plainListUpTo = 12;

class HubOverviewPage extends StatefulWidget {
  final HubCore? core;

  /// How often a joined hub is synchronised while the page is open.
  final Duration syncEvery;

  /// Stands as a tab of the shell: there is nowhere to go back to.
  final bool asTab;
  const HubOverviewPage({
    super.key,
    this.core,
    this.asTab = false,
    this.syncEvery = const Duration(seconds: 30),
  });

  @override
  State<HubOverviewPage> createState() => _HubOverviewPageState();
}

class _HubOverviewPageState extends State<HubOverviewPage> {
  late final HubCore _core = widget.core ?? HubCore.instance;
  final TextEditingController _title = TextEditingController();
  final _titleFocus = FocusNode();

  /// The new task field moves between the page and the board whole, with its
  /// focus and text.
  final _titleRow = GlobalKey();

  /// A wide board shows the new task field; [_wasDesk] was it wide last time.
  bool _composing = false;
  bool _wasDesk = false;
  final TextEditingController _invite = TextEditingController();

  List<HubRoom> _rooms = const [];
  HubRoom? _room;

  /// The views already read, by room: a project seen before is drawn at once.
  final Map<String, Map<String, dynamic>> _views = {};

  /// The view on screen and the room it belongs to; while the view of the
  /// chosen room is being read it is still the previous room's.
  Map<String, dynamic>? _view;
  String? _viewRoom;
  HubSyncState _sync = const HubSyncState('offline');

  /// Null until the core has said.
  bool? _joined;
  bool _joining = false;

  /// A periodic step still waiting for the core; the next tick is dropped.
  bool _ticking = false;
  HubError? _error;

  /// Why the last join failed; stays until the next attempt.
  HubError? _joinError;
  Timer? _syncTimer;
  Timer? _loadTimer;
  Timer? _pluginTimer;

  /// The hub is being loaded for the first time: by the call of this page or by
  /// the core on its own, between its attempts too.
  bool get _loading => _joining || _sync.joining;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _loadTimer?.cancel();
    _pluginTimer?.cancel();
    _title.dispose();
    _titleFocus.dispose();
    _invite.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    await _reload();
    if (!mounted || _joined != true) return;
    // Only an exchange brings a plugin: a hub that never joined carries none.
    if (_error == null) _watchPlugin();
    await _syncNow();
  }

  // START_HUB_PAGE_PLUGIN
  /// purpose: draw again when the plugin loaded after the hub was opened takes
  ///   over, without waiting for an exchange with the fleet to end.
  void _watchPlugin() {
    _pluginTimer?.cancel();
    var left = _pluginAsks;
    var asking = false;
    _pluginTimer = Timer.periodic(_pluginAsk, (timer) async {
      if (asking) return;
      asking = true;
      if (--left <= 0) timer.cancel();
      await _guard(() async {
        final sync = await _core.status();
        if (!mounted || sync.plugin == _sync.plugin) return;
        timer.cancel();
        setState(() => _sync = sync);
        _views.clear();
        if (_room case final room?) await _readView(room);
      });
      asking = false;
    });
  }
  // END_HUB_PAGE_PLUGIN

  /// A joined hub is synchronised while the page is open.
  void _keepSynced() {
    _syncTimer ??= Timer.periodic(widget.syncEvery, (_) => _syncNow());
  }

  // START_HUB_PAGE_RELOAD
  /// purpose: rooms, the chosen room's view and the sync state from the core.
  /// intent: the list and the state are on screen before the view is read.
  Future<void> _reload() => _guard(() async {
    final rooms = await _core.rooms();
    final sync = await _core.status();
    if (!mounted) return;
    final room =
        rooms.where((r) => r.id == _room?.id).firstOrNull ?? rooms.firstOrNull;
    setState(() {
      _rooms = rooms;
      _room = room;
      _sync = sync;
      if (!_joining) _joined = sync.joined;
    });
    if (_joined == true) _keepSynced();
    if (_loading) _followLoad();
    if (room != null) await _readView(room);
  });

  /// Reads one room's view; an answer for a room left meanwhile is only kept.
  Future<void> _readView(HubRoom room) async {
    final view = await _core.view(room.id);
    _views[room.id] = view;
    if (!mounted || _room?.id != room.id) return;
    setState(() {
      _view = view;
      _viewRoom = room.id;
    });
  }
  // END_HUB_PAGE_RELOAD

  /// Runs a hub step; its failure is the line under the sync state.
  Future<bool> _guard(Future<void> Function() step) async {
    try {
      await step();
      if (mounted && _error != null) setState(() => _error = null);
      return true;
    } on HubError catch (e) {
      if (e.message != _error?.message) HubCore.journal('hub_step_failed', e);
      if (mounted) setState(() => _error = e);
      return false;
    }
  }

  Future<void> _syncNow() async {
    if (_joining || _ticking) return;
    _ticking = true;
    try {
      await _core.trySync();
      if (mounted) await _reload();
    } finally {
      _ticking = false;
    }
  }

  // START_HUB_PAGE_FOLLOW_LOAD
  /// purpose: ask how the first load goes until it is over, then draw what came.
  /// intent: the load is the core's own: it goes on with no call of this page
  ///   waiting, so its end is read from the status.
  void _followLoad() {
    if (_loadTimer != null) return;
    var asking = false;
    _loadTimer = Timer.periodic(_loadAsk, (_) async {
      if (asking) return;
      asking = true;
      try {
        final sync = await _core.status();
        if (!mounted) return;
        // A join of this page holds the screen until the hub is here; the
        // exchange that ends it goes on behind the hub.
        if (sync.joining || (_joining && !sync.joined)) {
          setState(() => _sync = sync);
          return;
        }
        _joining = false;
        _stopFollowing();
        if (sync.joined) {
          _invite.clear();
          _views.clear();
        }
        await _reload();
        if (mounted && sync.joined) _watchPlugin();
      } on HubError catch (e) {
        // The join of this page reports its own failure.
        if (mounted && !_joining) setState(() => _error = e);
      } finally {
        asking = false;
      }
    });
  }

  void _stopFollowing() {
    _loadTimer?.cancel();
    _loadTimer = null;
  }

  /// One attempt now instead of at its time.
  Future<void> _retryLoad() async {
    await _core.trySync();
    if (mounted) await _reload();
  }
  // END_HUB_PAGE_FOLLOW_LOAD

  Future<void> _addTask() async {
    final title = _title.text.trim();
    final room = _room;
    if (title.isEmpty || room == null) return;
    final added = await _guard(
      () => _core.call('task_add', {'title': title, 'project': room.slug}),
    );
    if (!added || !mounted) return;
    // what was typed while the hub took the task stays
    if (_title.text.trim() == title) _title.clear();
    // the field was in use: a wide board keeps it open, with the focus
    _composing = true;
    await _reload();
    if (mounted) _titleFocus.requestFocus();
  }

  // START_HUB_PAGE_STATUS
  /// purpose: a tapped card shows the whole task and asks the new status.
  Future<void> _pickStatus(String id) async {
    final card = _cardOf(id);
    final project = _room?.slug;
    final status = await showDialog<String>(
      context: context,
      builder: (context) =>
          _TaskDialog(core: _core, id: id, project: project, card: card),
    );
    if (status == null || !mounted) return;
    final set = await _guard(
      () => _core.call('task_set', {'id': id, 'status': status}),
    );
    if (set && mounted) await _reload();
  }

  /// The card of task [id] in the view on screen; empty when it is not there.
  Map<Object?, Object?> _cardOf(String id) {
    final widgets = _view?['widgets'];
    if (widgets is! List) return const {};
    for (final entry in widgets) {
      final data = entry is Map ? entry['data'] : null;
      final columns = data is Map ? data['columns'] : null;
      if (columns is! Map) continue;
      for (final column in columns.values) {
        if (column is! List) continue;
        for (final card in column) {
          if (card is Map && card['id'] == id) return card;
        }
      }
    }
    return const {};
  }
  // END_HUB_PAGE_STATUS

  // START_HUB_PAGE_JOIN
  /// purpose: join by the pasted connection code, showing how the load goes.
  /// intent: a cut load is not a failed join: the core goes on with it, and the
  ///   page shows the wait instead of the error.
  Future<void> _join() async {
    final code = readConnectCode(_invite.text);
    if (code == null || _joining) return;
    setState(() {
      _joining = true;
      _joinError = null;
      _sync = const HubSyncState('joining');
    });
    _followLoad();
    HubError? failure;
    try {
      await _core.join(code);
    } on HubError catch (e) {
      failure = e;
    }
    _stopFollowing();
    if (failure != null) {
      try {
        final sync = await _core.status();
        // What the core keeps of the failure is shown from its status.
        if (sync.joining || sync.reason != null) failure = null;
      } on HubError {
        // The failure of the join is the one to show.
      }
    }
    if (!mounted) return;
    setState(() {
      _joining = false;
      _joinError = failure;
    });
    if (failure == null) {
      _invite.clear();
      _views.clear();
    }
    await _reload();
  }
  // END_HUB_PAGE_JOIN

  // START_HUB_PAGE_CHOOSE
  /// purpose: the tap answers at once: the project is marked, its view is drawn
  ///   from the cache or, until read, the previous one stays under a progress
  ///   line and takes no taps.
  void _choose(HubRoom room) {
    final kept = _views[room.id];
    setState(() {
      _room = room;
      // another project's field starts closed, unless a task is being typed
      _composing = _title.text.isNotEmpty;
      if (kept != null) {
        _view = kept;
        _viewRoom = room.id;
      }
    });
    _guard(() => _readView(room));
  }
  // END_HUB_PAGE_CHOOSE

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, page) => _page(
      context,
      // The phone page stands on the ground of the design, the cards on it;
      // beside the project list the work area is the surface.
      page.maxWidth >= _sideListFrom
          ? Theme.of(context).colorScheme.surface
          : BCPalette.of(context).bg,
    ),
  );

  /// The rows of the project list that stay in sight on any window.
  static const _rowsInSight = 8;

  /// Height the project list needs: its head, the filter and the rows.
  double get _listLeast =>
      34 +
      (_rooms.length > _plainListUpTo ? 56 : 0) +
      48.0 * (_rooms.length < _rowsInSight ? _rooms.length : _rowsInSight);

  /// The least the rows under the list are worth showing in.
  static const _underLeast = 120.0;

  Widget _page(BuildContext context, Color ground) {
    final media = MediaQuery.of(context);
    // too low for the list and the rows under it: the rows go to the header
    final low =
        media.size.width >= _sideListFrom &&
        media.size.height - media.padding.vertical - kToolbarHeight <
            _listLeast + _underLeast;
    final l10n = L10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: ground,
      appBar: AppBar(
        backgroundColor: ground,
        automaticallyImplyLeading: !widget.asTab,
        title: Text(l10n.agentHubOverviewTitle),
        actions: [
          if (low) _nav(wide: true, bar: true),
          ..._connectionActions(context),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, size) {
          final wide = size.maxWidth >= _sideListFrom;
          // A wide board takes the project's head and the new task field.
          final desk =
              size.maxWidth - 241 >= hubBoardFrom &&
              _room != null &&
              _viewRoom == _room?.id &&
              _taskTotal() != null;
          // a sync may bring the first tasks while one is being typed
          if (desk &&
              !_wasDesk &&
              (_titleFocus.hasFocus || _title.text.isNotEmpty)) {
            _composing = true;
          }
          _wasDesk = desk;
          final content = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _syncLine(context),
              if (!wide && _rooms.length > 1 && _rooms.length <= _stripUpTo)
                _projectStrip(),
              if (!wide) _nav(wide: false),
              if (_room case final room? when !desk)
                _projectHead(
                  context,
                  room,
                  pick: !wide && _rooms.length > _stripUpTo,
                ),
              if (!desk) _newTaskRow(l10n),
              if (_empty) _emptyHint(context),
              Expanded(
                child: _board(
                  header: desk ? _projectHead(context, _room!) : null,
                  composer: desk ? _newTaskRow(l10n, autofocus: true) : null,
                  plate: desk ? low : null,
                ),
              ),
            ],
          );
          if (!wide) return content;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                width: 240,
                color: scheme.surfaceContainerLowest,
                child: LayoutBuilder(
                  builder: (context, side) => Column(
                    children: [
                      Expanded(
                        child: HubProjectList(
                          rooms: _rooms,
                          chosen: _room?.id,
                          name: _name,
                          onChoose: _choose,
                          filter: _rooms.length > _plainListUpTo,
                        ),
                      ),
                      if (!low)
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: (side.maxHeight - _listLeast).clamp(
                              0,
                              double.infinity,
                            ),
                          ),
                          child: SingleChildScrollView(
                            primary: false,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _nav(wide: true),
                                if (side.maxHeight >= 560)
                                  ?_resourceColumn(side.maxHeight * 0.4),
                                if (desk) ?_machines(),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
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

  /// The hub's own stub project is called in the user's language.
  String _name(HubRoom r) => r.slug == 'home' && r.name == 'Home'
      ? L10n.of(context).hubHomeProject
      : r.name;

  String _stateText(L10n l10n) {
    if (hubFailureWord(l10n, _sync) case final word?) return word;
    if (_loading) return l10n.hubLoading;
    final state = switch (_sync.state) {
      'synced' => l10n.callScreenConnected,
      'syncing' => l10n.chatListSyncingTooltip,
      _ => l10n.hubOffline,
    };
    return _sync.unsent ? '$state · ${l10n.hubUnsent}' : state;
  }

  // START_HUB_PAGE_CONNECTION
  /// purpose: the fleet connection in the header: its state once there is one,
  ///   and the button that opens it.
  List<Widget> _connectionActions(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    // a hub of this device alone has no link to speak of
    final linked = _joined == true || _loading;
    return [
      if (linked)
        Center(
          child: Semantics(
            identifier: HubOverviewIds.syncState,
            child: Text(_stateText(l10n), style: theme.textTheme.bodySmall),
          ),
        ),
      Semantics(
        identifier: HubOverviewIds.link,
        button: true,
        child: IconButton(
          tooltip: l10n.hubConnectTitle,
          icon: BCIcon(
            !linked
                ? BCIcons.link
                : _sync.revoked ||
                      _sync.refusal != null ||
                      _sync.waiting ||
                      _sync.state == 'offline'
                ? BCIcons.cloudOff
                : _loading || _sync.state == 'syncing'
                ? BCIcons.cloudSync
                : BCIcons.cloudDone,
          ),
          onPressed: _openConnection,
        ),
      ),
    ];
  }

  /// purpose: the invitation is asked once, here; a joined hub shows its state.
  Future<void> _openConnection() async {
    final l10n = L10n.of(context);
    final material = MaterialLocalizations.of(context);
    final ask = _joined != true && !_loading;
    var broken = false;
    final connect = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) {
          void submit() {
            if (_invite.text.trim().isEmpty) return;
            if (readConnectCode(_invite.text) == null) {
              setDialog(() => broken = true);
            } else {
              Navigator.of(context).pop(true);
            }
          }

          return AlertDialog(
            title: Text(l10n.hubConnectTitle),
            content: ask
                ? Semantics(
                    identifier: HubOverviewIds.invite,
                    child: TextField(
                      controller: _invite,
                      autofocus: true,
                      // The code holds a key: not suggested, learned or
                      // shown.
                      obscureText: true,
                      enableSuggestions: false,
                      autocorrect: false,
                      decoration: InputDecoration(
                        hintText: l10n.hubInvite,
                        error: broken
                            ? Semantics(
                                identifier: HubOverviewIds.codeError,
                                container: true,
                                child: Text(
                                  l10n.hubCodeBroken,
                                  maxLines: 3,
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.error,
                                      ),
                                ),
                              )
                            : null,
                      ),
                      onChanged: (_) {
                        if (broken) setDialog(() => broken = false);
                      },
                      onSubmitted: (_) => submit(),
                    ),
                  )
                : Text(_stateText(l10n)),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(
                  ask ? material.cancelButtonLabel : material.closeButtonLabel,
                ),
              ),
              if (ask)
                Semantics(
                  identifier: HubOverviewIds.connect,
                  button: true,
                  child: FilledButton(
                    onPressed: submit,
                    child: Text(l10n.hubConnect),
                  ),
                ),
            ],
          );
        },
      ),
    );
    if (!mounted) return;
    if (connect == true) {
      await _join();
    } else {
      _invite.clear();
    }
  }
  // END_HUB_PAGE_CONNECTION

  // START_HUB_PAGE_EMPTY
  /// purpose: a hub of this device with no task anywhere says so, with the way
  ///   to connect.
  bool get _empty {
    final widgets = _view?['widgets'];
    return _joined == false &&
        !_loading &&
        _rooms.every((r) => (r.open ?? 0) == 0) &&
        widgets is List &&
        !widgets.any(_hasCards);
  }

  static bool _hasCards(Object? entry) {
    final data = entry is Map ? entry['data'] : null;
    final columns = data is Map ? data['columns'] : null;
    return columns is Map &&
        columns.values.any((c) => c is List && c.isNotEmpty);
  }

  Widget _emptyHint(BuildContext context) {
    final l10n = L10n.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            identifier: HubOverviewIds.emptyHint,
            container: true,
            child: Text(
              l10n.hubEmptyHint,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Semantics(
            identifier: HubOverviewIds.hintConnect,
            button: true,
            child: TextButton.icon(
              onPressed: _openConnection,
              icon: const BCIcon(BCIcons.link, size: 18),
              label: Text(l10n.hubConnect),
            ),
          ),
        ],
      ),
    );
  }
  // END_HUB_PAGE_EMPTY

  /// purpose: which project is below: its name, open tasks and last movement;
  ///   with [pick] the whole line opens the list of projects.
  Widget _projectHead(BuildContext context, HubRoom room, {bool pick = false}) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final total = room.id == _viewRoom ? _taskTotal() : null;
    final facts = [
      if (room.open case final open?) l10n.hubOpenCount(open),
      if (room.at case final at?)
        l10n.hubChanged(
          formatTimestamp(at * 1000, Localizations.localeOf(context)),
        ),
    ].join(' · ');
    final head = Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Semantics(
                  identifier: HubOverviewIds.projectHead,
                  container: true,
                  child: Text(
                    _name(room),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleLarge,
                  ),
                ),
              ),
              if (pick) const BCIcon(BCIcons.chevD),
            ],
          ),
          if ((total, room.open) case (final all?, final open?) when all > 0)
            Semantics(
              identifier: HubOverviewIds.progress,
              container: true,
              child: Text(
                '${l10n.hubColumnDone} ${all - open}/$all',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
          if (facts.isNotEmpty)
            Text(
              facts,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
    if (!pick) return head;
    return Semantics(
      identifier: HubOverviewIds.projectCurrent,
      button: true,
      container: true,
      explicitChildNodes: true,
      child: InkWell(
        onTap: _pickProject,
        // the head is a button here: its name is the project it shows
        child: Semantics(label: _name(room), child: head),
      ),
    );
  }

  // START_HUB_PAGE_PICK
  /// purpose: the narrow screen's list of projects, over the page.
  Future<void> _pickProject() async {
    final room = await showModalBottomSheet<HubRoom>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: FractionallySizedBox(
          heightFactor: 0.85,
          child: HubProjectList(
            rooms: _rooms,
            chosen: _room?.id,
            name: _name,
            filter: true,
            onChoose: (r) => Navigator.of(context).pop(r),
          ),
        ),
      ),
    );
    if (room != null && mounted) _choose(room);
  }
  // END_HUB_PAGE_PICK

  /// Every task of the room, as the view's kanban counts them.
  int? _taskTotal() {
    final widgets = _view?['widgets'];
    if (widgets is! List) return null;
    for (final entry in widgets) {
      final data = entry is Map ? entry['data'] : null;
      if (data is Map && data['columns'] is Map && data['tasks'] is int) {
        return data['tasks'] as int;
      }
    }
    return null;
  }

  // START_HUB_PAGE_RESOURCES
  /// purpose: the view's resources part, or null without one.
  HubResources? _viewResources() {
    final widgets = _view?['widgets'];
    if (widgets is! List) return null;
    for (final entry in widgets) {
      if (entry is! Map || entry['type'] != 'ResourceMap') continue;
      if (entry['data'] case final Map<Object?, Object?> data) {
        return HubResources.fromData(data);
      }
    }
    return null;
  }

  /// purpose: one `resources` call of the plugin; null when it failed.
  Future<HubResources?> _askResources(Map<String, Object?> query) async {
    try {
      final answer = await _core.call('resources', query);
      return answer is Map ? HubResources.fromData(answer) : null;
    } on HubError catch (e) {
      HubCore.journal('hub_resources_unread', e);
      return null;
    }
  }

  Widget _nav({required bool wide, bool bar = false}) {
    final widgets = _view?['widgets'];
    return HubNav(
      wide: wide,
      bar: bar,
      laws: hubViewLines(widgets, 'LawsCard'),
      journal: hubViewEntries(widgets),
      resources: _viewResources()?.all,
      onResources: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (context) => HubResourcesPage(ask: _askResources),
        ),
      ),
    );
  }

  /// The most linked card and its neighbours, no higher than [most].
  Widget? _resourceColumn(double most) {
    final graph = _viewResources();
    if (graph == null) return null;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: most),
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
        child: HubResourceMap(
          graph: graph,
          around: (name) => _askResources({'around': name, 'depth': 1}),
        ),
      ),
    );
  }
  // END_HUB_PAGE_RESOURCES

  /// The machines plate under the project list; nothing before an exchange.
  Widget? _machines() {
    final at = _sync.at;
    final widgets = _view?['widgets'];
    if (at == null || widgets is! List) return null;
    for (final entry in widgets) {
      if (entry is! Map || entry['type'] != 'MachinesPlate') continue;
      if (entry['data'] case {'n': final num n}) {
        return Padding(
          padding: const EdgeInsets.all(8),
          child: HubMachinesPlate(n.toInt(), at),
        );
      }
    }
    return null;
  }

  Widget _board({Widget? header, Widget? composer, bool? plate}) {
    final view = _view;
    if (view != null) {
      final stale = _viewRoom != _room?.id;
      return Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              ignoring: stale,
              child: HubViewBoard(
                key: ValueKey(_viewRoom),
                package: view,
                onTask: _pickStatus,
                exchangedAt: _sync.at,
                header: header,
                composer: composer,
                composing: _composing,
                onComposing: (open) => setState(() => _composing = open),
                plate: plate,
                openCount: _rooms
                    .where((r) => r.id == _viewRoom)
                    .firstOrNull
                    ?.open,
              ),
            ),
          ),
          if (stale)
            const Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: LinearProgressIndicator(),
            ),
        ],
      );
    }
    if (_error != null) return const SizedBox.shrink();
    return const Center(child: CircularProgressIndicator());
  }

  // START_HUB_PAGE_SYNC_LINE
  /// purpose: how the first load goes and what went wrong.
  /// intent: a load that waits says why it was cut and when it goes on; one that
  ///   stopped (key revoked, repository refused or never answered) says why and
  ///   promises nothing. The line is a phrase of the app's language; the core's
  ///   words are behind "details".
  Widget _syncLine(BuildContext context) {
    final l10n = L10n.of(context);
    final error = _error;
    final reason = _sync.reason;
    // why a join that does not go on by itself failed
    final join = _loading || _joined == true
        ? null
        : reason != null
        ? HubError(reason, kind: _sync.kind)
        : _joinError;
    final shown = error is HubKeyUnavailable ? null : error;
    String phrase(String? kind, String? message) =>
        hubFailureText(l10n, kind, message);
    final failure = _sync.failure;
    // the standing failure of a connected hub; a load and a join that did not
    // go through have their own lines
    final stands =
        failure != null && (_sync.revoked || (_sync.joined && !_sync.joining));
    final lines = [
      // a revoked key says why the join failed
      if (join != null && !_sync.revoked)
        l10n.hubJoinFailed(phrase(join.kind, join.message)),
      if (_sync.waiting && reason != null)
        l10n.hubLoadCut(phrase(_sync.kind, reason)),
      if (stands) phrase(failure, reason),
      if (shown != null)
        l10n.agentHubLoadError(phrase(shown.kind, shown.message)),
    ];
    final details = <String>{
      if (join != null && join is! HubKeyUnavailable) join.message,
      if (_sync.waiting || stands) ?reason,
      ?_sync.refusal,
      ?shown?.message,
    }.where((d) => d.isNotEmpty).join('\n');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_loading && !_sync.waiting)
          LinearProgressIndicator(value: _sync.unpacked),
        for (final line in lines)
          _failureLine(context, HubOverviewIds.errorLine, line),
        if (details.isNotEmpty)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Semantics(
              identifier: HubOverviewIds.errorDetails,
              button: true,
              child: TextButton(
                onPressed: () => showHubDetails(context, details),
                child: Text(l10n.hubDetails),
              ),
            ),
          ),
        if (error is HubKeyUnavailable)
          _failureLine(
            context,
            HubOverviewIds.keyUnavailable,
            l10n.hubKeyUnavailable,
          ),
        if (_loading) ..._loadLines(context),
      ],
    );
  }

  List<Widget> _loadLines(BuildContext context) {
    final l10n = L10n.of(context);
    final String line;
    if (_sync.retryAt case final at? when _sync.joining) {
      final left = at - DateTime.now().millisecondsSinceEpoch ~/ 1000;
      line = l10n.hubLoadRetryIn(left < 0 ? 0 : left);
    } else {
      line = switch ((_sync.phase, _sync.done, _sync.total)) {
        (_, final done?, final total?) => l10n.hubLoadFiles(done, total),
        ('download', _, _) => l10n.hubLoadReceived(
          (_sync.received ?? 0) / (1024 * 1024),
        ),
        ('unpack', _, _) => l10n.hubLoadUnpack(
          (_sync.received ?? 0) / (1024 * 1024),
        ),
        _ => l10n.hubLoadConnecting,
      };
    }
    return [
      Semantics(
        identifier: HubOverviewIds.loadLine,
        container: true,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
          child: Text(line),
        ),
      ),
      if (_sync.waiting)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Semantics(
            identifier: HubOverviewIds.loadRetry,
            button: true,
            child: TextButton.icon(
              onPressed: _retryLoad,
              icon: const BCIcon(BCIcons.refresh, size: 18),
              label: Text(l10n.hubLoadRetry),
            ),
          ),
        ),
    ];
  }
  // END_HUB_PAGE_SYNC_LINE

  Widget _failureLine(BuildContext context, String id, String line) =>
      Semantics(
        identifier: id,
        container: true,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
          child: Text(
            line,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      );

  Widget _newTaskRow(L10n l10n, {bool autofocus = false}) => Padding(
    key: _titleRow,
    padding: const EdgeInsets.fromLTRB(14, 8, 6, 0),
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            identifier: HubOverviewIds.newTask,
            child: TextField(
              controller: _title,
              focusNode: _titleFocus,
              autofocus: autofocus,
              decoration: InputDecoration(
                hintText: l10n.hubNewTask,
                isDense: true,
                enabledBorder: FluffyThemes.quietFieldBorder(context),
              ),
              // a submitted task leaves the focus for the next one
              onEditingComplete: () {},
              onSubmitted: (_) => _addTask(),
            ),
          ),
        ),
        Semantics(
          identifier: HubOverviewIds.addTask,
          button: true,
          child: IconButton(
            tooltip: l10n.hubAddTask,
            icon: const Icon(Icons.add_task_outlined),
            onPressed: _addTask,
          ),
        ),
      ],
    ),
  );

  /// The name, and the open count set apart from it as in the wide list.
  Widget _chipLabel(BuildContext context, HubRoom r) {
    final scheme = Theme.of(context).colorScheme;
    final selected = r.id == _room?.id;
    final color = selected
        ? hubTextColor(scheme.primary, scheme.onSurface)
        : r.open == 0
        ? scheme.onSurfaceVariant
        : scheme.onSurface;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(_name(r), style: TextStyle(color: color)),
        if ((r.open ?? 0) > 0) ...[
          const SizedBox(width: 10),
          Text(
            '${r.open}',
            style: TextStyle(
              color: selected
                  ? hubTextColor(scheme.primary, scheme.onSurface)
                  : scheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  Widget _projectStrip() => SizedBox(
    height: 48,
    child: ListView.builder(
      addAutomaticKeepAlives: false,
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
      itemCount: _rooms.length,
      itemBuilder: (context, i) {
        final r = _rooms[i];
        return Padding(
          padding: const EdgeInsets.only(right: 6),
          child: Semantics(
            identifier: HubOverviewIds.project,
            child: ChoiceChip(
              label: _chipLabel(context, r),
              selectedColor: Theme.of(context).colorScheme.primaryContainer,
              selected: r.id == _room?.id,
              onSelected: (_) => _choose(r),
            ),
          ),
        );
      },
    ),
  );
}

// START_HUB_PAGE_TASK_DIALOG
/// The core cuts a card's title here.
const _cardTitleChars = 160;

/// purpose: one task's whole text, what is known of it and the statuses to
///   choose from; pops the chosen status.
/// intent: the card's title is on screen at once, the full text takes its place
///   when the hub's plugin answers `task_get`. A plugin without that action
///   leaves the title, said to be the beginning when the card cut it.
class _TaskDialog extends StatefulWidget {
  final HubCore core;
  final String id;
  final String? project;
  final Map<Object?, Object?> card;

  const _TaskDialog({
    required this.core,
    required this.id,
    required this.project,
    required this.card,
  });

  @override
  State<_TaskDialog> createState() => _TaskDialogState();
}

class _TaskDialogState extends State<_TaskDialog> {
  late String _text = '${widget.card['title'] ?? ''}';

  /// Null until the plugin has answered or failed.
  bool? _complete;

  /// What happened to the task, oldest first; an older plugin tells none.
  List<Map<Object?, Object?>> _history = const [];

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    final shown = _text;
    var text = shown;
    var complete = shown.runes.length < _cardTitleChars;
    var history = const <Map<Object?, Object?>>[];
    try {
      final answer = await widget.core.call('task_get', {
        'id': widget.id,
        'project': ?widget.project,
      });
      if (answer is Map) {
        final full = {
          for (final part in [answer['title'], answer['text']])
            if (part is String && part.isNotEmpty) part,
        }.join('\n\n');
        if (answer['history'] case final List<Object?> events) {
          history = events.whereType<Map<Object?, Object?>>().toList();
        }
        if (full.isNotEmpty) {
          text = full;
          complete = answer['complete'] == true;
        }
      }
    } on HubError catch (e) {
      HubCore.journal('hub_task_text_unread', e);
    }
    if (!mounted) return;
    setState(() {
      _text = text;
      _complete = complete;
      _history = history;
    });
  }

  /// One event as "when · what · who"; the hub writes its time in UTC.
  String _event(L10n l10n, Map<Object?, Object?> event) {
    final ts = event['ts'];
    final time = ts is String ? DateTime.tryParse('${ts}Z') : null;
    final by = event['by'];
    // the package's own word for the event, when it has one
    final label = event['label'];
    final language = Localizations.maybeLocaleOf(context)?.languageCode;
    final said = label is Map ? label[language] ?? label['en'] : null;
    final what = said is String
        ? said
        : switch (event['status']) {
            'open' => l10n.hubStatusOpen,
            'in_progress' => l10n.hubStatusInProgress,
            'blocked' => l10n.hubStatusBlocked,
            'done' => l10n.hubStatusDone,
            'closed' => l10n.hubStatusClosed,
            _ => switch (event['ev']) {
              'add' => l10n.hubHistoryAdded,
              'review' => l10n.hubReviewColumn,
              _ => l10n.hubHistoryChanged,
            },
          };
    return [
      if (time != null)
        formatTimestamp(
          time.millisecondsSinceEpoch,
          Localizations.maybeLocaleOf(context),
        ),
      what,
      if (by is String && by.isNotEmpty) by,
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final height = MediaQuery.sizeOf(context).height;
    final updated = widget.card['updated'];
    final assignee = widget.card['assignee'];
    final meta = [
      widget.id,
      if (assignee is String && assignee.isNotEmpty) assignee,
      if (updated is num)
        formatTimestamp(
          updated.toInt() * 1000,
          Localizations.maybeLocaleOf(context),
        ),
    ].join(' · ');
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 560, maxHeight: height * 0.85),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                identifier: HubOverviewIds.taskMeta,
                container: true,
                child: Text(meta, style: theme.textTheme.bodySmall),
              ),
              const SizedBox(height: 8),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Semantics(
                        identifier: HubOverviewIds.taskText,
                        container: true,
                        child: SelectableText(_text),
                      ),
                      if (_history.isNotEmpty)
                        Semantics(
                          identifier: HubOverviewIds.taskHistory,
                          container: true,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Text(
                              [
                                l10n.hubTaskHistory,
                                for (final event in _history)
                                  _event(l10n, event),
                              ].join('\n'),
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (_complete == false)
                Semantics(
                  identifier: HubOverviewIds.taskTextPartial,
                  container: true,
                  child: Text(
                    l10n.hubTaskTextPartial,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
              const Divider(),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: height * 0.35),
                child: SingleChildScrollView(
                  child: Wrap(
                    spacing: 4,
                    runSpacing: 4,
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
                          child: TextButton(
                            onPressed: () => Navigator.of(context).pop(value),
                            child: Text(label),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// END_HUB_PAGE_TASK_DIALOG
