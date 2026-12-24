// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

part of 'hub_widgets.dart';

// START_HUB_RESOURCE_MAP
/// Width a node with its name asks for, and the height of its cell.
const double _nodeWidth = 96;
const double _nodeHeight = 46;
const double _dotCentre = 10;

/// One resource card as the core tells it: its name and its kind.
typedef HubResource = ({String name, String kind});

/// One link from a card to another, under the name of the field it stands in.
typedef HubResourceLink = ({String from, String rel, String to});

/// purpose: the order the nodes take cells in: linked cards next to each other,
///   the best connected group first, cards without a link by kind and name.
List<HubResource> hubResourceOrder(
  List<HubResource> items,
  List<HubResourceLink> links,
) {
  final byName = {for (final item in items) item.name: item};
  final near = <String, Set<String>>{};
  for (final link in links) {
    if (!byName.containsKey(link.from) || !byName.containsKey(link.to)) {
      continue;
    }
    if (link.from == link.to) continue;
    (near[link.from] ??= <String>{}).add(link.to);
    (near[link.to] ??= <String>{}).add(link.from);
  }
  int byDegree(String a, String b) {
    final more = (near[b]?.length ?? 0).compareTo(near[a]?.length ?? 0);
    return more != 0 ? more : a.compareTo(b);
  }

  final seen = <String>{};
  final out = <HubResource>[];
  for (final start in near.keys.toList()..sort(byDegree)) {
    if (!seen.add(start)) continue;
    final queue = [start];
    for (var i = 0; i < queue.length; i++) {
      out.add(byName[queue[i]]!);
      for (final next in near[queue[i]]!.toList()..sort(byDegree)) {
        if (seen.add(next)) queue.add(next);
      }
    }
  }
  final alone =
      [
        for (final item in byName.values)
          if (!seen.contains(item.name)) item,
      ]..sort((a, b) {
        final kind = a.kind.compareTo(b.kind);
        return kind != 0 ? kind : a.name.compareTo(b.name);
      });
  return out..addAll(alone);
}

/// The resources of the hub as a graph: a dot per card coloured by its kind, a
/// line per link, what a card is linked with under the graph after a tap. Every
/// node has a cell of its own, so no two ever lie on one another.
class HubResourceMap extends StatefulWidget {
  const HubResourceMap({
    super.key,
    required this.items,
    required this.links,
    required this.total,
    this.maxGraphHeight = double.infinity,
  });

  /// The `data` of the plugin's part.
  factory HubResourceMap.fromData(
    Map<Object?, Object?> data, {
    Key? key,
    double maxGraphHeight = double.infinity,
  }) {
    // an empty list can come as an empty table
    List<Map<Object?, Object?>> rows(Object? value) => [
      if (value is List) ...value.whereType<Map<Object?, Object?>>(),
    ];
    final items = [
      for (final item in rows(data['items']))
        if (item['slug'] case final String name)
          (name: name, kind: '${item['type'] ?? ''}'),
    ];
    return HubResourceMap(
      key: key,
      maxGraphHeight: maxGraphHeight,
      items: items,
      links: [
        for (final link in rows(data['edges']))
          if (link case {'from': final String from, 'to': final String to})
            (from: from, rel: '${link['rel'] ?? ''}', to: to),
      ],
      total: switch (data['total']) {
        final int total => total,
        _ => items.length,
      },
    );
  }

  final List<HubResource> items;
  final List<HubResourceLink> links;

  /// Cards there are; the core lists no more than a hundred of them.
  final int total;

  /// A higher graph scrolls inside the card.
  final double maxGraphHeight;

  @override
  State<HubResourceMap> createState() => _HubResourceMapState();
}

class _HubResourceMapState extends State<HubResourceMap> {
  String? _chosen;

  static Color _kindColor(BCPalette p, List<String> kinds, String kind) {
    final tones = [p.acc, p.amber, p.blue, p.violet, p.red, p.ink3];
    return tones[kinds.indexOf(kind) % tones.length];
  }

  Widget _dot(Color color, double size) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );

  /// The chosen card: its kind, what it points at and what points at it.
  String _caption(HubResource card) {
    final grouped = <String, List<String>>{};
    for (final link in widget.links) {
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

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    final small = BCTokens.itemTitle.copyWith(
      color: p.ink2,
      fontSize: 11,
      fontWeight: FontWeight.w400,
    );
    final nodes = hubResourceOrder(widget.items, widget.links);
    final kinds = {for (final node in nodes) node.kind}.toList()..sort();
    final chosen = nodes.where((n) => n.name == _chosen).firstOrNull;
    return Semantics(
      identifier: HubOverviewIds.resources,
      container: true,
      explicitChildNodes: true,
      child: HubPanel(
        icon: Icons.hub_outlined,
        title: l10n?.hubResourcesTitle ?? '',
        child: nodes.isEmpty
            ? Semantics(
                identifier: HubOverviewIds.resourcesEmpty,
                container: true,
                child: Text(l10n?.hubResourcesEmpty ?? '', style: small),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: widget.maxGraphHeight,
                    ),
                    child: SingleChildScrollView(
                      primary: false,
                      child: _graph(context, p, small, nodes, kinds),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 10,
                    runSpacing: 2,
                    children: [
                      for (final kind in kinds)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _dot(_kindColor(p, kinds, kind), 7),
                            const SizedBox(width: 4),
                            Text(kind, style: small),
                          ],
                        ),
                    ],
                  ),
                  if (widget.total > nodes.length)
                    Text(
                      l10n?.hubShownOf(nodes.length, widget.total) ??
                          '${nodes.length} / ${widget.total}',
                      style: small,
                    ),
                  if (chosen != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Semantics(
                        identifier: HubOverviewIds.resourceCaption,
                        container: true,
                        child: Text(
                          _caption(chosen),
                          style: small.copyWith(color: p.ink),
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }

  Widget _graph(
    BuildContext context,
    BCPalette p,
    TextStyle small,
    List<HubResource> nodes,
    List<String> kinds,
  ) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final height = _nodeHeight + 16 * (scale > 1 ? scale - 1 : 0);
    return LayoutBuilder(
      builder: (context, size) {
        final columns = math.max(1, size.maxWidth ~/ _nodeWidth);
        final width = size.maxWidth / columns;
        final rows = (nodes.length + columns - 1) ~/ columns;
        Offset at(int i) => Offset(
          (i % columns) * width + width / 2,
          (i ~/ columns) * height + _dotCentre,
        );
        final places = {
          for (var i = 0; i < nodes.length; i++) nodes[i].name: at(i),
        };
        return SizedBox(
          height: rows * height,
          child: Stack(
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _LinkPainter(
                    places: places,
                    links: widget.links,
                    chosen: _chosen,
                    color: p.bd2,
                    lit: p.acc,
                    step: Size(width, height),
                  ),
                ),
              ),
              for (var i = 0; i < nodes.length; i++)
                Positioned(
                  left: (i % columns) * width,
                  top: (i ~/ columns) * height,
                  width: width,
                  height: height,
                  child: _node(p, small, nodes[i], kinds),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _node(
    BCPalette p,
    TextStyle small,
    HubResource card,
    List<String> kinds,
  ) {
    final chosen = card.name == _chosen;
    return Semantics(
      identifier: HubOverviewIds.resource,
      container: true,
      button: true,
      selected: chosen,
      label: '${card.name}, ${card.kind}',
      child: GestureDetector(
        key: HubOverviewKeys.resource(card.name),
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _chosen = chosen ? null : card.name),
        child: ExcludeSemantics(
          child: Column(
            children: [
              SizedBox(
                height: _dotCentre * 2,
                child: Center(
                  child: _dot(
                    _kindColor(p, kinds, card.kind),
                    chosen ? 16 : 11,
                  ),
                ),
              ),
              // the name covers the lines that run below it
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 3),
                color: p.sur,
                child: Text(
                  card.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: chosen ? small.copyWith(color: p.ink) : small,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The links between the dots; those of the chosen card stand out. A link that
/// would run through the dots between its ends is bent round them.
class _LinkPainter extends CustomPainter {
  _LinkPainter({
    required this.places,
    required this.links,
    required this.chosen,
    required this.color,
    required this.lit,
    required this.step,
  });

  final Map<String, Offset> places;
  final List<HubResourceLink> links;
  final String? chosen;
  final Color color;
  final Color lit;
  final Size step;

  @override
  void paint(Canvas canvas, Size size) {
    for (final top in const [false, true]) {
      for (final link in links) {
        final from = places[link.from], to = places[link.to];
        if (from == null || to == null) continue;
        final mine = link.from == chosen || link.to == chosen;
        if (mine != top) continue;
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = mine ? 2 : 1
          ..color = mine
              ? lit
              : color.withValues(alpha: chosen == null ? 0.8 : 0.3);
        final path = Path()..moveTo(from.dx, from.dy);
        final d = to - from;
        final sameRow = d.dy.abs() < 1 && d.dx.abs() > step.width * 1.5;
        final sameColumn = d.dx.abs() < 1 && d.dy.abs() > step.height * 1.5;
        if (sameRow || sameColumn) {
          final bend = sameRow
              ? Offset(0, -_dotCentre * 2)
              : Offset(step.width * 0.6, 0);
          final mid = from + d / 2 + bend;
          path.quadraticBezierTo(mid.dx, mid.dy, to.dx, to.dy);
        } else {
          path.lineTo(to.dx, to.dy);
        }
        canvas.drawPath(path, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_LinkPainter old) =>
      old.chosen != chosen ||
      old.color != color ||
      old.lit != lit ||
      old.step != step ||
      !mapEquals(old.places, places) ||
      !listEquals(old.links, links);
}

// END_HUB_RESOURCE_MAP
