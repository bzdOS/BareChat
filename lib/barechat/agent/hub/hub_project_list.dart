// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/agent/hub/hub_project_list.dart
// purpose: The hub's projects one under another, with the open counts and, for
//   a long list, a filter by name: the wide screen's side list and the sheet a
//   narrow one opens.
// intent: a fleet hub has dozens of projects; the order is the caller's.
// END_AI_HEADER

import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart' show hubTextColor;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Height of a row: fixed, so the list finds a row without building the ones
/// before it.
const double _rowExtent = 48;

/// purpose: the projects whose shown name or slug has [typed] in it, whatever
///   the case; all of them for an empty [typed].
List<HubRoom> findProjects(
  List<HubRoom> rooms,
  String typed,
  String Function(HubRoom) name,
) {
  final wanted = typed.trim().toLowerCase();
  if (wanted.isEmpty) return rooms;
  return [
    for (final r in rooms)
      if (name(r).toLowerCase().contains(wanted) ||
          r.slug.toLowerCase().contains(wanted))
        r,
  ];
}

class HubProjectList extends StatefulWidget {
  final List<HubRoom> rooms;
  final String? chosen;

  /// What a project is called on screen.
  final String Function(HubRoom) name;
  final void Function(HubRoom) onChoose;

  /// The filter field stands above the list.
  final bool filter;
  const HubProjectList({
    super.key,
    required this.rooms,
    required this.chosen,
    required this.name,
    required this.onChoose,
    required this.filter,
  });

  @override
  State<HubProjectList> createState() => _HubProjectListState();
}

class _HubProjectListState extends State<HubProjectList> {
  final _typed = TextEditingController();
  final _scroll = ScrollController();

  /// The row the arrows stand on; null until a key or a letter.
  int? _mark;

  List<HubRoom> get _found => widget.filter
      ? findProjects(widget.rooms, _typed.text, widget.name)
      : widget.rooms;

  int _chosenAt(List<HubRoom> rooms) =>
      rooms.indexWhere((r) => r.id == widget.chosen);

  @override
  void initState() {
    super.initState();
    _showLater(_chosenAt(_found));
  }

  /// The chosen project stays in sight when the core's order moves it.
  @override
  void didUpdateWidget(HubProjectList old) {
    super.didUpdateWidget(old);
    final at = _chosenAt(_found);
    if (old.chosen != widget.chosen ||
        old.rooms.indexWhere((r) => r.id == old.chosen) !=
            widget.rooms.indexWhere((r) => r.id == widget.chosen)) {
      _showLater(at);
    }
  }

  @override
  void dispose() {
    _typed.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _showLater(int at) {
    if (at < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final view = _scroll.position;
      final top = at * _rowExtent;
      if (top >= view.pixels &&
          top + _rowExtent <= view.pixels + view.viewportDimension) {
        return;
      }
      _scroll.jumpTo(top.clamp(0, view.maxScrollExtent).toDouble());
    });
  }

  // START_HUB_PROJECT_LIST_KEYS
  /// purpose: the arrows move the mark, Enter takes the marked project, Esc
  ///   empties the filter.
  void _move(int by) {
    final rooms = _found;
    if (rooms.isEmpty) return;
    final from = _mark ?? _chosenAt(rooms);
    final to = (from + by).clamp(0, rooms.length - 1);
    setState(() => _mark = to);
    _showLater(to);
  }

  void _take() {
    final rooms = _found;
    final at = _mark;
    if (at == null || at >= rooms.length) return;
    widget.onChoose(rooms[at]);
  }

  void _filtered(String typed) {
    setState(() => _mark = typed.trim().isEmpty ? null : 0);
    if (_scroll.hasClients) _scroll.jumpTo(0);
    if (_mark == null) _showLater(_chosenAt(_found));
  }

  void _clear() {
    _typed.clear();
    _filtered('');
  }
  // END_HUB_PROJECT_LIST_KEYS

  Widget _field(L10n l10n) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
      const SingleActivator(LogicalKeyboardKey.enter): _take,
      const SingleActivator(LogicalKeyboardKey.numpadEnter): _take,
      const SingleActivator(LogicalKeyboardKey.escape): _clear,
    },
    child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Semantics(
        identifier: HubOverviewIds.projectFilter,
        child: TextField(
          controller: _typed,
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const BCIcon(BCIcons.search, size: 18),
            hintText: l10n.hubFindProject,
          ),
          textInputAction: TextInputAction.search,
          onChanged: _filtered,
          // the keyboard stays with the list
          onEditingComplete: () {},
          onSubmitted: (_) => _take(),
        ),
      ),
    ),
  );

  Widget _row(BuildContext context, HubRoom r, bool marked) {
    final scheme = Theme.of(context).colorScheme;
    final chosen = r.id == widget.chosen;
    final quiet = r.open == 0 && !chosen;
    return Semantics(
      identifier: HubOverviewIds.project,
      child: ListTile(
        dense: true,
        leading: BCIcon(
          BCIcons.hub,
          size: 16,
          color: chosen ? scheme.primary : scheme.onSurfaceVariant,
        ),
        horizontalTitleGap: 8,
        selectedColor: hubTextColor(scheme.primary, scheme.onSurface),
        title: Text(
          widget.name(r),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: quiet
              ? TextStyle(color: scheme.onSurface.withValues(alpha: 0.45))
              : null,
        ),
        trailing: (r.open ?? 0) == 0 ? null : Text('${r.open}'),
        selected: chosen,
        selectedTileColor: scheme.primaryContainer,
        tileColor: marked ? scheme.surfaceContainerHighest : null,
        onTap: () => widget.onChoose(r),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final rooms = _found;
    final list = ListView.builder(
      addAutomaticKeepAlives: false,
      controller: _scroll,
      itemExtent: _rowExtent,
      itemCount: rooms.length,
      itemBuilder: (context, i) => _row(context, rooms[i], i == _mark),
    );
    final head = Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
      child: Text(
        l10n.hubProjects.toUpperCase(),
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
    Widget tinted(Widget child) =>
        Material(type: MaterialType.transparency, child: child);
    if (!widget.filter) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          head,
          Expanded(child: tinted(list)),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        head,
        _field(l10n),
        Expanded(
          child: rooms.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(16),
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: Semantics(
                      identifier: HubOverviewIds.noProject,
                      container: true,
                      child: Text(l10n.hubNoProject),
                    ),
                  ),
                )
              : Material(type: MaterialType.transparency, child: list),
        ),
      ],
    );
  }
}
