// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/agent/hub/hub_resources_page.dart
// purpose: the resources of the hub over the whole width: search, the cards by
//   kind a page at a time, and for a chosen card what is linked to it, one or
//   two steps away. The whole graph is drawn nowhere.
// intent: every answer is the plugin's `resources`; when the core hands over
//   only its first cards, the page says how many of all it holds.
// END_AI_HEADER

import 'dart:async';

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// What the screen asks the plugin; null when it could not answer.
typedef HubResourcesAsk =
    Future<HubResources?> Function(Map<String, Object?> query);

/// Width from which the list and the chosen card stand side by side.
const double _twoPanes = 720;

class HubResourcesPage extends StatefulWidget {
  const HubResourcesPage({super.key, required this.ask});

  final HubResourcesAsk ask;

  @override
  State<HubResourcesPage> createState() => _HubResourcesPageState();
}

class _HubResourcesPageState extends State<HubResourcesPage> {
  final _query = TextEditingController();
  Timer? _typing;
  String? _kind;
  int _offset = 0;
  HubResources? _page;

  /// [_page] answers a search or a chosen kind, so its count is of the found.
  bool _narrowed = false;
  bool _failed = false;
  String? _chosen;
  int _asked = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _typing?.cancel();
    _query.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final turn = ++_asked;
    final query = _query.text.trim(), kind = _kind;
    final page = await widget.ask({
      'query': query,
      'type': ?kind,
      'offset': _offset,
    });
    // an older answer must not cover a newer one
    if (!mounted || turn != _asked) return;
    setState(() {
      _failed = page == null;
      if (page == null) return;
      _page = page;
      _narrowed = query.isNotEmpty || kind != null;
    });
  }

  void _typed(String _) {
    _typing?.cancel();
    _typing = Timer(const Duration(milliseconds: 250), () {
      _offset = 0;
      _load();
    });
  }

  void _choose(String name, bool wide) {
    if (wide) {
      setState(() => _chosen = name);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          appBar: AppBar(title: Text(L10n.of(context).hubNavResources)),
          body: HubResourceDetail(ask: widget.ask, name: name),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final page = _page;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          page == null
              ? l10n.hubNavResources
              : '${l10n.hubNavResources} · ${page.all}',
        ),
      ),
      body: LayoutBuilder(
        builder: (context, size) {
          final wide = size.maxWidth >= _twoPanes;
          final list = _list(context, wide);
          if (!wide) return list;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: 340, child: list),
              const VerticalDivider(width: 1),
              Expanded(
                child: _chosen == null
                    ? Center(child: Text(l10n.hubResourcesPick))
                    : HubResourceDetail(
                        key: ValueKey(_chosen),
                        ask: widget.ask,
                        name: _chosen!,
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _list(BuildContext context, bool wide) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final page = _page;
    final items = [...?page?.items]
      ..sort((a, b) {
        final kind = a.kind.compareTo(b.kind);
        return kind != 0 ? kind : a.name.compareTo(b.name);
      });
    // a heading before each kind, then its cards
    final rows = <Object>[];
    for (final (i, item) in items.indexed) {
      if (i == 0 || items[i - 1].kind != item.kind) rows.add(item.kind);
      rows.add(item);
    }
    final count = page == null || items.isEmpty
        ? null
        : _narrowed
        ? [
            page.partial
                ? l10n.hubResourcesFoundAmong(page.total, page.held, page.all)
                : l10n.hubResourcesFound(page.total, page.all),
            if (page.total > items.length)
              l10n.hubShownOf(_offset + items.length, page.total),
          ].join(' · ')
        : page.partial
        ? l10n.hubShownOf(page.held, page.all)
        : page.total > items.length
        ? l10n.hubShownOf(_offset + items.length, page.total)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Semantics(
            identifier: HubOverviewIds.resourcesSearch,
            textField: true,
            child: TextField(
              controller: _query,
              onChanged: _typed,
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const BCIcon(BCIcons.search),
                hintText: l10n.hubResourcesSearch,
              ),
            ),
          ),
        ),
        if (page != null && page.kinds.isNotEmpty)
          // every kind is in reach without dragging sideways with a mouse
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 132),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final kind in page.kinds)
                    Semantics(
                      identifier: HubOverviewIds.resourcesKind,
                      button: true,
                      selected: _kind == kind.kind,
                      child: FilterChip(
                        key: HubOverviewKeys.resourcesKind(kind.kind),
                        showCheckmark: false,
                        label: Text('${kind.kind} · ${kind.count}'),
                        selected: _kind == kind.kind,
                        onSelected: (on) {
                          _kind = on ? kind.kind : null;
                          _offset = 0;
                          _load();
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (count != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            child: Semantics(
              identifier: HubOverviewIds.resourcesCount,
              container: true,
              child: Text(count, style: theme.textTheme.bodySmall),
            ),
          ),
        Expanded(
          child: _failed
              ? Center(child: Text(l10n.hubResourcesFailed))
              : page == null
              ? const Center(child: CircularProgressIndicator())
              : items.isEmpty
              ? Center(
                  child: Semantics(
                    identifier: HubOverviewIds.resourcesEmpty,
                    container: true,
                    child: Text(
                      page.all == 0
                          ? l10n.hubResourcesEmpty
                          // an older core: the card may be among the others
                          : page.partial
                          ? l10n.hubResourcesNoneAmong(page.held, page.all)
                          : l10n.hubResourcesNoneFound,
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView.builder(
                addAutomaticKeepAlives: false,
                  itemCount: rows.length,
                  itemBuilder: (context, i) => switch (rows[i]) {
                    final HubResource item => Semantics(
                      identifier: HubOverviewIds.resourcesRow,
                      container: true,
                      button: true,
                      selected: wide && item.name == _chosen,
                      label: '${item.name}, ${item.kind}',
                      child: InkWell(
                        key: HubOverviewKeys.resourcesRow(item.name),
                        onTap: () => _choose(item.name, wide),
                        child: ExcludeSemantics(
                          child: Container(
                            color: wide && item.name == _chosen
                                ? theme.colorScheme.secondaryContainer
                                : null,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 8,
                            ),
                            child: Row(
                              children: [
                                BCIcon(
                                  BCIcons.circle,
                                  size: 10,
                                  color: hubKindColor(context, item.kind),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    item.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (item.degree > 0)
                                  Text(
                                    '${item.degree}',
                                    style: theme.textTheme.bodySmall,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    final kind => Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      child: Text('$kind', style: theme.textTheme.titleSmall),
                    ),
                  },
                ),
        ),
        if (page != null && !page.partial && page.total > items.length)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Semantics(
                identifier: HubOverviewIds.resourcesPrev,
                button: true,
                child: IconButton(
                  icon: const BCIcon(BCIcons.chevL),
                  tooltip: MaterialLocalizations.of(context).previousPageTooltip,
                  onPressed: _offset == 0
                      ? null
                      : () {
                          _offset = _offset > 100 ? _offset - 100 : 0;
                          _load();
                        },
                ),
              ),
              Semantics(
                identifier: HubOverviewIds.resourcesNext,
                button: true,
                child: IconButton(
                  icon: const BCIcon(BCIcons.chevR),
                  tooltip: MaterialLocalizations.of(context).nextPageTooltip,
                  onPressed: _offset + items.length >= page.total
                      ? null
                      : () {
                          _offset += items.length;
                          _load();
                        },
                ),
              ),
            ],
          ),
      ],
    );
  }
}

/// One card and what is linked to it, one or two steps away; a tap on a card of
/// the tree makes it the centre.
class HubResourceDetail extends StatefulWidget {
  const HubResourceDetail({super.key, required this.ask, required this.name});

  final HubResourcesAsk ask;
  final String name;

  @override
  State<HubResourceDetail> createState() => _HubResourceDetailState();
}

class _HubResourceDetailState extends State<HubResourceDetail> {
  late String _center = widget.name;
  int _depth = 1;
  HubResources? _graph;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final center = _center, depth = _depth;
    final graph = await widget.ask({'around': center, 'depth': depth});
    if (mounted && center == _center && depth == _depth) {
      setState(() => _graph = graph);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final graph = _graph;
    if (graph == null) return const Center(child: CircularProgressIndicator());
    final rows = hubResourceTree(graph);
    return ListView(
      addAutomaticKeepAlives: false,
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 8,
          children: [
            for (final depth in const [1, 2])
              Semantics(
                identifier: HubOverviewIds.resourcesDepth,
                button: true,
                selected: _depth == depth,
                child: ChoiceChip(
                  key: HubOverviewKeys.resourcesDepth('$depth'),
                  showCheckmark: false,
                  label: Text(l10n.hubResourcesSteps(depth)),
                  selected: _depth == depth,
                  onSelected: (_) {
                    setState(() => _depth = depth);
                    _load();
                  },
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (rows.isEmpty)
          Text(l10n.hubResourcesNoneFound)
        else ...[
          Semantics(
            identifier: HubOverviewIds.resourceCaption,
            container: true,
            child: Text(
              hubResourceCaption(rows.first.card, graph.links),
              style: theme.textTheme.bodyMedium,
            ),
          ),
          // an older core: links to cards it did not hand over are not here
          if (graph.partial)
            Semantics(
              identifier: HubOverviewIds.resourcesPartial,
              container: true,
              child: Text(
                l10n.hubResourcesLinksAmong(graph.held, graph.all),
                style: theme.textTheme.bodySmall,
              ),
            )
          else if (graph.total > graph.items.length)
            Text(
              l10n.hubShownOf(graph.items.length, graph.total),
              style: theme.textTheme.bodySmall,
            ),
          const SizedBox(height: 12),
          Semantics(
            identifier: HubOverviewIds.resourcesTree,
            container: true,
            explicitChildNodes: true,
            child: HubResourceTree(
              rows: rows,
              detailed: true,
              onTap: (name) {
                setState(() => _center = name);
                _load();
              },
            ),
          ),
        ],
      ],
    );
  }
}
