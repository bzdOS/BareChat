// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

part of 'hub_widgets.dart';

// START_HUB_RESOURCES
/// One resource card as the plugin tells it: name, kind and how many cards it
/// is linked with.
typedef HubResource = ({String name, String kind, int degree});

/// One link from a card to another, under the name of the field it stands in.
typedef HubResourceLink = ({String from, String rel, String to});

/// purpose: an answer of the plugin's `resources`: a page of the cards, or one
///   card with what is linked to it.
class HubResources {
  const HubResources({
    this.items = const [],
    this.links = const [],
    this.kinds = const [],
    this.all = 0,
    this.total = 0,
    this.held = 0,
    this.partial = false,
    this.center,
  });

  factory HubResources.fromData(Map<Object?, Object?> data) {
    // an empty list can come as an empty table
    Iterable<Map<Object?, Object?>> rows(Object? value) =>
        value is List ? value.whereType<Map<Object?, Object?>>() : const [];
    int number(Object? value, int or) => value is num ? value.toInt() : or;
    final items = [
      for (final item in rows(data['items']))
        if (item['slug'] case final String name)
          (
            name: name,
            kind: '${item['type'] ?? ''}',
            degree: number(item['degree'], 0),
          ),
    ];
    final total = number(data['total'], items.length);
    return HubResources(
      items: items,
      links: [
        for (final link in rows(data['edges']))
          if (link case {'from': final String from, 'to': final String to})
            (from: from, rel: '${link['rel'] ?? ''}', to: to),
      ],
      kinds: [
        for (final kind in rows(data['kinds']))
          (kind: '${kind['type']}', count: number(kind['count'], 0)),
      ],
      all: number(data['all'], total),
      total: total,
      held: number(data['held'], items.length),
      partial: data['partial'] == true,
      center: data['center'] is String ? data['center'] as String : null,
    );
  }

  final List<HubResource> items;
  final List<HubResourceLink> links;
  final List<({String kind, int count})> kinds;

  /// Cards of the hub, those that matched, and those the core handed over.
  final int all;
  final int total;
  final int held;

  /// The answer is made out of [held] cards only: an older core lists no more.
  final bool partial;

  /// The card a neighbourhood stands around.
  final String? center;
}

/// One line of a drawn tree: the card, how deep it stands, the line it hangs
/// from and the link it hangs by.
typedef HubResourceRow = ({
  HubResource card,
  int level,
  int parent,
  String rel,
});

/// purpose: a neighbourhood as a tree from its centre: every card once, under
///   the card nearest the centre that links it, children right below it, so no
///   two lines cross. At most [most] lines, the nearest cards first.
List<HubResourceRow> hubResourceTree(HubResources graph, {int? most}) {
  final byName = {for (final item in graph.items) item.name: item};
  final root = byName[graph.center] ?? graph.items.firstOrNull;
  if (root == null) return const [];
  final children = <String, List<(HubResource, String)>>{};
  final seen = {root.name};
  final queue = [root.name];
  var room = (most ?? graph.items.length) - 1;
  for (var i = 0; i < queue.length && room > 0; i++) {
    final at = queue[i];
    for (final item in graph.items) {
      if (room <= 0 || seen.contains(item.name)) continue;
      String? rel;
      for (final link in graph.links) {
        if (link.from == at && link.to == item.name) rel = '${link.rel} →';
        if (link.to == at && link.from == item.name) rel = '← ${link.rel}';
        if (rel != null) break;
      }
      if (rel == null) continue;
      seen.add(item.name);
      queue.add(item.name);
      (children[at] ??= []).add((item, rel));
      room--;
    }
  }
  final rows = <HubResourceRow>[];
  void add(HubResource card, int level, int parent, String rel) {
    final index = rows.length;
    rows.add((card: card, level: level, parent: parent, rel: rel));
    for (final (child, by)
        in children[card.name] ?? const <(HubResource, String)>[]) {
      add(child, level + 1, index, by);
    }
  }

  add(root, 0, -1, '');
  return rows;
}

/// purpose: what a card is linked with, as words: its kind and, by the name of
///   the field, the cards it points at and those pointing at it.
String hubResourceCaption(HubResource card, List<HubResourceLink> links) {
  final grouped = <String, List<String>>{};
  for (final link in links) {
    if (link.from == card.name) {
      (grouped[link.rel] ??= []).add(link.to);
    } else if (link.to == card.name) {
      (grouped['← ${link.rel}'] ??= []).add(link.from);
    }
  }
  return [
    card.name,
    card.kind,
    for (final entry in grouped.entries)
      '${entry.key}: ${entry.value.join(', ')}',
  ].join(' · ');
}

/// purpose: a kind's colour, the same wherever the kind is shown.
Color hubKindColor(BuildContext context, String kind) {
  final p = _palette(context);
  final tones = [p.acc, p.amber, p.blue, p.violet, p.red, p.ink3];
  return tones[kind.codeUnits.fold(0, (a, b) => a + b) % tones.length];
}

/// How far a level stands to the right of the one above, and the dot's centre.
const double _indent = 18;
const double _dotAt = 8;

/// Cards around a centre as a tree: a dot coloured by kind, the name to its
/// right, a line down and across from the card it hangs from.
class HubResourceTree extends StatelessWidget {
  const HubResourceTree({
    super.key,
    required this.rows,
    required this.onTap,
    this.detailed = false,
  });

  final List<HubResourceRow> rows;
  final void Function(String name) onTap;

  /// The kind and the link stand beside the name.
  final bool detailed;

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    final line = MediaQuery.textScalerOf(context).scale(1);
    final height = 26.0 * (line > 1 ? line : 1);
    final name = BCTokens.itemTitle.copyWith(
      color: p.ink,
      fontSize: 12,
      fontWeight: FontWeight.w400,
    );
    return CustomPaint(
      painter: _TreePainter(rows: rows, height: height, color: p.bd2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, row) in rows.indexed)
            Semantics(
              identifier: HubOverviewIds.resource,
              container: true,
              button: true,
              selected: i == 0,
              label: '${row.card.name}, ${row.card.kind}',
              child: InkWell(
                key: HubOverviewKeys.resource(row.card.name),
                onTap: () => onTap(row.card.name),
                child: ExcludeSemantics(
                  child: SizedBox(
                    height: height,
                    child: Row(
                      children: [
                        SizedBox(width: row.level * _indent + _dotAt - 6),
                        Container(
                          width: 12,
                          height: 12,
                          decoration: BoxDecoration(
                            color: hubKindColor(context, row.card.kind),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            row.card.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: i == 0
                                ? name.copyWith(fontWeight: FontWeight.w700)
                                : name,
                          ),
                        ),
                        if (detailed) ...[
                          const SizedBox(width: 10),
                          Flexible(
                            child: Text(
                              [
                                row.card.kind,
                                if (row.rel.isNotEmpty) row.rel,
                              ].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: name.copyWith(color: p.ink2, fontSize: 11),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _TreePainter extends CustomPainter {
  _TreePainter({required this.rows, required this.height, required this.color});

  final List<HubResourceRow> rows;
  final double height;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3
      ..color = color;
    Offset at(int i) =>
        Offset(rows[i].level * _indent + _dotAt, i * height + height / 2);
    for (var i = 1; i < rows.length; i++) {
      final from = at(rows[i].parent), to = at(i);
      canvas.drawPath(
        Path()
          ..moveTo(from.dx, from.dy + 6)
          ..lineTo(from.dx, to.dy)
          ..lineTo(to.dx - 6, to.dy),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_TreePainter old) =>
      old.color != color || old.height != height || old.rows != rows;
}

/// Cards of the narrow column: the centre and its neighbours.
const int hubColumnNodes = 6;

/// The resources in the side column: the most linked card and its neighbours,
/// a tap makes a card the centre, its links stand below.
class HubResourceMap extends StatefulWidget {
  const HubResourceMap({super.key, required this.graph, this.around});

  final HubResources graph;

  /// The neighbourhood of a card; null leaves the taps without an effect.
  final Future<HubResources?> Function(String name)? around;

  @override
  State<HubResourceMap> createState() => _HubResourceMapState();
}

class _HubResourceMapState extends State<HubResourceMap> {
  HubResources? _moved;
  String? _center;

  @override
  void didUpdateWidget(HubResourceMap old) {
    super.didUpdateWidget(old);
    // a new view of the hub: the chosen card is asked for again
    if (_center case final name? when old.graph != widget.graph) _go(name);
  }

  Future<void> _go(String name) async {
    _center = name;
    final graph = await widget.around?.call(name);
    if (mounted && _center == name && graph != null) {
      setState(() => _moved = graph);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    final small = BCTokens.itemTitle.copyWith(
      color: p.ink2,
      fontSize: 11,
      fontWeight: FontWeight.w400,
    );
    final graph = _moved ?? widget.graph;
    final rows = hubResourceTree(graph, most: hubColumnNodes);
    return Semantics(
      identifier: HubOverviewIds.resources,
      container: true,
      explicitChildNodes: true,
      child: HubPanel(
        icon: Icons.hub_outlined,
        title: l10n?.hubResourcesTitle ?? '',
        child: rows.isEmpty
            ? Semantics(
                identifier: HubOverviewIds.resourcesEmpty,
                container: true,
                child: Text(l10n?.hubResourcesEmpty ?? '', style: small),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  HubResourceTree(rows: rows, onTap: _go),
                  const SizedBox(height: 6),
                  Semantics(
                    identifier: HubOverviewIds.resourceCaption,
                    container: true,
                    child: Text(
                      hubResourceCaption(rows.first.card, graph.links),
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: small,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

// END_HUB_RESOURCES
