// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_HUB_WIDGETS
/// purpose: Pure render widgets for the hub rfw vocabulary (step 1).
/// input: data args + callbacks; no hub logic, no data fetching.
/// output: Flutter widgets registered in hub_widget_library.dart.
/// usedBy: [hub_widget_library.dart, rfw host]
/// END_HUB_WIDGETS

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/utils.dart' show formatTimestamp;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

part 'hub_report_widgets.dart';
part 'hub_resource_map.dart';

// START_HUB_PALETTE
/// purpose: the hub widgets' colours as the roles of the app's colour scheme,
///   so they follow every theme the app has (dark, OLED). Amber has no role
///   and stays the token.
BCPalette _palette(BuildContext context) {
  final theme = Theme.of(context);
  final c = theme.colorScheme;
  final base =
      theme.extension<BCPalette>() ??
      (theme.brightness == Brightness.dark ? BCTokens.dark : BCTokens.light);
  return base.copyWith(
    sur: c.surface,
    sur2: c.surfaceContainerHighest,
    bd: c.outlineVariant,
    bd2: c.outline,
    ink: c.onSurface,
    ink2: c.onSurfaceVariant,
    ink3: c.onSurfaceVariant,
    acc: c.primary,
    accSoft: c.primaryContainer,
    accInk: c.onPrimary,
    blue: c.secondary,
    blueSoft: c.secondaryContainer,
    violet: c.tertiary,
    violetSoft: c.tertiaryContainer,
    red: c.error,
    redSoft: c.errorContainer,
  );
}
// END_HUB_PALETTE

/// A token colour as text on its own tint or on white: a fifth of the ink added,
/// which keeps the contrast at 4.5 or more.
Color hubTextColor(Color color, Color ink) => Color.lerp(color, ink, 0.2)!;

Color _toneColor(BCPalette p, String? tone) {
  switch (tone) {
    case 'acc':
      return p.acc;
    case 'blue':
      return p.blue;
    case 'amber':
      return p.amber;
    case 'violet':
      return p.violet;
    case 'red':
      return p.red;
    case 'slate':
      return p.slate;
    default:
      return p.ink3;
  }
}

Color _toneSoft(BCPalette p, String? tone) {
  switch (tone) {
    case 'acc':
      return p.accSoft;
    case 'blue':
      return p.blueSoft;
    case 'amber':
      return p.amberSoft;
    case 'violet':
      return p.violetSoft;
    case 'red':
      return p.redSoft;
    case 'slate':
      return p.slateSoft;
    default:
      return p.sur2;
  }
}

/// One task. Every field but the id is drawn only when it came; the words of
/// status, priority and time are the caller's.
class HubTaskCard extends StatelessWidget {
  const HubTaskCard({
    super.key,
    required this.id,
    required this.title,
    required this.priority,
    this.priorityText,
    this.status,
    this.statusText,
    this.updated,
    this.assignee,
    this.dep,
    this.depText,
    this.live = false,
    this.checks = const <String>[],
    this.onOpen,
  });

  final String id;
  final String title;
  final String priority;
  final String? priorityText;
  final String? status;
  final String? statusText;

  /// When the task last changed, ready to show.
  final String? updated;
  final String? assignee;
  final String? dep;

  /// What the task waits for, ready to show.
  final String? depText;
  final bool live;

  /// Review marks, one per project that must rule.
  final List<String> checks;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    final meta = BCTokens.meta.copyWith(color: p.ink2);
    final flag = switch (priority) {
      'high' => p.red,
      'med' => p.amber,
      _ => p.slate,
    };
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(BCTokens.radiusCard),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: p.sur,
          border: Border.all(
            color: live ? p.blue : p.bd,
            width: live ? 1.3 : 1,
          ),
          borderRadius: BorderRadius.circular(BCTokens.radiusCard),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    id,
                    style: BCTokens.mono.copyWith(
                      color: p.ink2,
                      fontSize: BCTokens.meta.fontSize,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (priorityText case final text? when text.isNotEmpty)
                  _field(
                    HubOverviewIds.cardPriority,
                    HubOverviewKeys.cardPriority(id),
                    // a flag of the priority's colour; the word is its hint
                    // and its accessible name
                    Tooltip(
                      message: text,
                      excludeFromSemantics: true,
                      child: BCIcon(
                        BCIcons.flag,
                        size: 14,
                        color: flag,
                        semanticLabel: text,
                      ),
                    ),
                  ),
              ],
            ),
            if (title.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(
                title,
                style: BCTokens.label.copyWith(color: p.ink),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
            const SizedBox(height: 7),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (assignee case final who? when who.isNotEmpty)
                  _field(
                    HubOverviewIds.cardAssignee,
                    HubOverviewKeys.cardAssignee(id),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _HubAvatar(who),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            who,
                            style: BCTokens.chip.copyWith(color: p.ink2),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (statusText case final text? when text.isNotEmpty)
                  _field(
                    HubOverviewIds.cardStatus,
                    HubOverviewKeys.cardStatus(id),
                    _HubTag(text, switch (status) {
                      'blocked' => p.amber,
                      _ => p.ink2,
                    }),
                  ),
                if (depText case final text? when text.isNotEmpty)
                  _HubTag(text, p.ink2),
                if (checks.isNotEmpty) HubReviewMarks(checks),
                if (updated case final when_? when when_.isNotEmpty)
                  _field(
                    HubOverviewIds.cardUpdated,
                    HubOverviewKeys.cardUpdated(id),
                    Text(when_, style: meta),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// purpose: a name's initial on a soft circle, the same colour for the same
///   name everywhere.
class _HubAvatar extends StatelessWidget {
  const _HubAvatar(this.name);
  final String name;

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    final tones = [
      (p.acc, p.accSoft),
      (p.blue, p.blueSoft),
      (p.violet, p.violetSoft),
      (p.amber, p.amberSoft),
    ];
    final sum = name.codeUnits.fold(0, (a, b) => a + b);
    final (color, soft) = tones[sum % tones.length];
    final side = MediaQuery.textScalerOf(context).scale(18);
    return ExcludeSemantics(
      child: Container(
        width: side,
        height: side,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: soft,
          shape: BoxShape.circle,
          border: Border.all(color: color),
        ),
        child: Text(
          name.isEmpty
              ? ''
              : String.fromCharCode(name.runes.first).toUpperCase(),
          style: BCTokens.chip.copyWith(
            color: hubTextColor(color, p.ink),
            height: 1,
          ),
        ),
      ),
    );
  }
}

/// purpose: a card's field under its schema id and the task's key.
Widget _field(String identifier, Key key, Widget child) => KeyedSubtree(
  key: key,
  child: Semantics(identifier: identifier, container: true, child: child),
);

/// A word on the tint of its colour.
class _HubTag extends StatelessWidget {
  const _HubTag(this.text, this.color);
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(BCTokens.radiusPill),
    ),
    child: Text(
      text,
      style: BCTokens.chip.copyWith(
        color: hubTextColor(color, _palette(context).ink),
      ),
    ),
  );
}

class HubStatusChip extends StatelessWidget {
  const HubStatusChip({
    super.key,
    required this.kind,
    required this.title,
    this.body,
    this.time,
    this.onOpen,
  });

  final String kind;
  final String title;
  final String? body;
  final String? time;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    final tone = switch (kind) {
      'dead' => 'red',
      'lead' => 'blue',
      'claim' => 'violet',
      'done' => 'acc',
      _ => 'slate',
    };
    final c = _toneColor(p, tone);
    final bg = _toneSoft(p, tone);
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(BCTokens.radiusInput),
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(BCTokens.radiusInput),
          border: Border.all(color: c.withValues(alpha: 0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: c.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(BCTokens.radiusChip),
                  ),
                  child: Text(kind, style: BCTokens.chip.copyWith(color: c)),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    style: BCTokens.label.copyWith(color: p.ink),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (time != null && time!.isNotEmpty)
                  Text(time!, style: BCTokens.meta.copyWith(color: p.ink3)),
              ],
            ),
            if (body != null && body!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                body!,
                style: BCTokens.bodySmall.copyWith(color: p.ink2),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class HubJournalRow extends StatefulWidget {
  const HubJournalRow({
    super.key,
    required this.kind,
    required this.text,
    this.time,
    this.tone,
    this.onTap,
  });

  final String kind;
  final String text;
  final String? time;
  final String? tone;
  final VoidCallback? onTap;

  @override
  State<HubJournalRow> createState() => _HubJournalRowState();
}

class _HubJournalRowState extends State<HubJournalRow> {
  bool _whole = false;

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    final c = _toneColor(p, widget.tone ?? 'slate');
    // a grey word on its own tint is too pale to read
    final ink = c == p.slate || c == p.ink3 ? p.ink2 : c;
    final time = widget.time;
    return InkWell(
      onTap: widget.onTap ?? () => setState(() => _whole = !_whole),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _HubTag(widget.kind, ink),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                widget.text,
                style: BCTokens.bodySmall.copyWith(color: p.ink),
                maxLines: _whole ? null : 2,
                overflow: _whole ? null : TextOverflow.ellipsis,
              ),
            ),
            if (time != null && time.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(time, style: BCTokens.meta.copyWith(color: p.ink2)),
              ),
          ],
        ),
      ),
    );
  }
}

/// A card with a head of its own: the journal, the laws, the graph.
class HubPanel extends StatelessWidget {
  const HubPanel({
    super.key,
    required this.icon,
    required this.title,
    required this.child,
  });

  final BCGlyph icon;
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: p.sur,
        border: Border.all(color: p.bd),
        borderRadius: BorderRadius.circular(BCTokens.radiusCard),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              BCIcon(icon, size: 16, color: p.acc),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  title,
                  style: BCTokens.itemTitle.copyWith(color: p.ink),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }
}

class HubPresencePill extends StatelessWidget {
  const HubPresencePill({
    super.key,
    required this.name,
    required this.state,
    required this.kind,
    this.stateText,
    this.onTap,
  });

  final String name;
  final String state; // working|waiting|gone
  final String kind; // agent|role

  /// The state in the reader's language.
  final String? stateText;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    final dot = switch (state) {
      'working' => p.acc,
      'waiting' => p.amber,
      _ => p.slate,
    };
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(BCTokens.radiusPill),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _HubAvatar(name),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                name,
                style: BCTokens.label.copyWith(color: p.ink),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 5),
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
            ),
            if (stateText case final text? when text.isNotEmpty) ...[
              const SizedBox(width: 4),
              Text(text, style: BCTokens.meta.copyWith(color: p.ink2)),
            ],
          ],
        ),
      ),
    );
  }
}

class HubPresenceStrip extends StatelessWidget {
  const HubPresenceStrip({
    super.key,
    required this.people,
    this.title,
    this.stateText,
    this.onSelect,
  });

  final List<Map<String, Object?>> people;
  final String? title;
  final String? Function(String state)? stateText;
  final void Function(String name)? onSelect;

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    if (people.isEmpty) {
      return Text('—', style: BCTokens.bodySmall.copyWith(color: p.ink2));
    }
    return Wrap(
      spacing: 18,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (title case final text?)
          Text(
            text.toUpperCase(),
            style: BCTokens.caption.copyWith(color: p.ink2),
          ),
        for (final person in people)
          HubPresencePill(
            name: (person['name'] ?? '').toString(),
            state: (person['state'] ?? 'gone').toString(),
            kind: (person['kind'] ?? 'agent').toString(),
            stateText: stateText?.call((person['state'] ?? '').toString()),
            onTap: onSelect == null
                ? null
                : () => onSelect!((person['name'] ?? '').toString()),
          ),
      ],
    );
  }
}

class HubSyncChip extends StatelessWidget {
  const HubSyncChip({super.key, required this.mode, this.text, this.onTap});

  final String mode; // direct|relay|offline
  final String? text;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    final tone = switch (mode) {
      'direct' => 'acc',
      'relay' => 'amber',
      _ => 'slate',
    };
    final c = _toneColor(p, tone);
    final bg = _toneSoft(p, tone);
    final label = text ?? mode;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(BCTokens.radiusPill),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(BCTokens.radiusPill),
          border: Border.all(color: c.withValues(alpha: 0.4)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            BCIcon(BCIcons.refresh, size: 12, color: c),
            const SizedBox(width: 4),
            Text(label, style: BCTokens.chip.copyWith(color: c)),
          ],
        ),
      ),
    );
  }
}

class HubLawsCard extends StatelessWidget {
  const HubLawsCard({
    super.key,
    required this.laws,
    this.title = '',
    this.onOpen,
  });

  final List<String> laws;
  final String title;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(BCTokens.radiusCard),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: p.sur,
          border: Border.all(color: p.bd),
          borderRadius: BorderRadius.circular(BCTokens.radiusCard),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                BCIcon(BCIcons.scale, size: 16, color: p.acc),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    title,
                    style: BCTokens.itemTitle.copyWith(color: p.ink),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < laws.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '§${i + 1}  ',
                        style: BCTokens.label.copyWith(color: p.acc),
                      ),
                      TextSpan(text: laws[i]),
                    ],
                  ),
                  style: BCTokens.bodySmall.copyWith(color: p.ink2),
                ),
              ),
            if (laws.isEmpty)
              Text('—', style: BCTokens.bodySmall.copyWith(color: p.ink3)),
          ],
        ),
      ),
    );
  }
}

class HubMetricSpark extends StatelessWidget {
  const HubMetricSpark({
    super.key,
    required this.values,
    this.label,
    this.tone,
    this.framed = true,
  });

  final List<double> values;
  final String? label;
  final String? tone;

  /// On a card of its own; false for a graph that stands in a row.
  final bool framed;

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    final c = _toneColor(p, tone ?? 'acc');
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: framed
          ? BoxDecoration(
              color: p.sur,
              border: Border.all(color: p.bd),
              borderRadius: BorderRadius.circular(BCTokens.radiusCard),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (label != null && label!.isNotEmpty)
            Text(label!, style: BCTokens.chip.copyWith(color: p.ink3)),
          const SizedBox(height: 4),
          SizedBox(
            height: 36,
            width: 120,
            child: CustomPaint(
              painter: _SparkPainter(values: values, color: c),
            ),
          ),
        ],
      ),
    );
  }
}

class _SparkPainter extends CustomPainter {
  _SparkPainter({required this.values, required this.color});
  final List<double> values;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    final maxV = values.reduce((a, b) => a > b ? a : b);
    final minV = values.reduce((a, b) => a < b ? a : b);
    final span = (maxV - minV).abs() < 0.0001 ? 1.0 : (maxV - minV);
    final dx = values.length == 1
        ? size.width
        : size.width / (values.length - 1);
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = dx * i;
      final y = size.height - ((values[i] - minV) / span) * size.height;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _SparkPainter old) =>
      old.values != values || old.color != color;
}

class HubTaskStepper extends StatelessWidget {
  const HubTaskStepper({
    super.key,
    required this.steps,
    required this.currentIndex,
  });

  final List<String> steps;
  final int currentIndex;

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < steps.length; i++) ...[
          _StepDot(
            label: steps[i],
            done: i < currentIndex,
            current: i == currentIndex,
            palette: p,
          ),
          if (i < steps.length - 1)
            Container(
              width: 18,
              height: 2,
              color: i < currentIndex ? p.acc : p.bd2,
            ),
        ],
      ],
    );
  }
}

class _StepDot extends StatelessWidget {
  const _StepDot({
    required this.label,
    required this.done,
    required this.current,
    required this.palette,
  });
  final String label;
  final bool done;
  final bool current;
  final BCPalette palette;

  @override
  Widget build(BuildContext context) {
    final c = (done || current) ? palette.acc : palette.bd2;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: done ? c : Colors.transparent,
            border: Border.all(color: c, width: 2),
            shape: BoxShape.circle,
          ),
          child: done
              ? BCIcon(BCIcons.check, size: 9, color: palette.accInk)
              : null,
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: BCTokens.chip.copyWith(
            color: current ? palette.ink : palette.ink3,
          ),
        ),
      ],
    );
  }
}

// START_HUB_DEP_GRAPH
/// purpose: what waits for what: a column per step of the longest chain before
///   a task, the edges of the critical path in the accent.
/// input: nodes `{id, title?, state?: done|work|open}`, edges `(from, to)`, the
///   ids of the critical path.
class HubDepGraph extends StatelessWidget {
  const HubDepGraph({
    super.key,
    required this.nodes,
    required this.edges,
    required this.critical,
  });

  final List<Map<String, String>> nodes;
  final List<(String, String)> edges;
  final List<String> critical;

  /// Steps before each task; a cycle stops where it closes.
  Map<String, int> _depths() {
    final depth = {for (final n in nodes) n['id']!: 0};
    for (var round = 0; round < nodes.length; round++) {
      var moved = false;
      for (final (from, to) in edges) {
        final a = depth[from], b = depth[to];
        if (a != null && b != null && b < a + 1 && a + 1 < nodes.length) {
          depth[to] = a + 1;
          moved = true;
        }
      }
      if (!moved) break;
    }
    return depth;
  }

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final width = 116 * scale, height = 34 * scale, label = 17 * scale;
    final stepX = width + 30, stepY = height + label + 12;
    final depth = _depths();
    final at = <String, Offset>{};
    final filled = <int, int>{};
    for (final n in nodes) {
      final d = depth[n['id']]!;
      final row = filled[d] ?? 0;
      filled[d] = row + 1;
      at[n['id']!] = Offset(d * stepX, row * stepY);
    }
    var w = 0.0, h = 0.0;
    for (final o in at.values) {
      if (o.dx + width > w) w = o.dx + width;
      if (o.dy + height + label > h) h = o.dy + height + label;
    }
    final l10n = Localizations.of<L10n>(context, L10n);
    final graph = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SizedBox(
        width: w,
        height: h,
        child: CustomPaint(
          painter: _DepPainter(
            edges: [
              for (final (from, to) in edges)
                if (at[from] != null && at[to] != null)
                  (
                    at[from]! + Offset(width, height / 2),
                    at[to]! + Offset(0, height / 2),
                    critical.contains(from) && critical.contains(to),
                  ),
            ],
            color: p.bd2,
            accent: p.acc,
          ),
          child: Stack(
            children: [
              for (final n in nodes)
                Positioned(
                  left: at[n['id']]!.dx,
                  top: at[n['id']]!.dy,
                  width: width,
                  child: _node(p, n, height),
                ),
            ],
          ),
        ),
      ),
    );
    if (edges.isEmpty || l10n == null) return graph;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        graph,
        const SizedBox(height: 8),
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [
            if (critical.length > 1)
              _legend(p, p.acc, 2.2, l10n.hubGraphCritical),
            _legend(p, p.bd2, 1.4, l10n.hubGraphWaits),
          ],
        ),
      ],
    );
  }

  /// A sample of an edge and what such an edge means.
  Widget _legend(BCPalette p, Color color, double width, String text) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(width: 18, height: width, color: color),
      const SizedBox(width: 6),
      Text(text, style: BCTokens.chip.copyWith(color: p.ink2)),
    ],
  );

  Widget _node(BCPalette p, Map<String, String> n, double height) {
    final on = critical.contains(n['id']);
    final dot = switch (n['state']) {
      'done' => p.acc,
      'work' => p.blue,
      _ => p.slate,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: on ? p.accSoft : p.sur,
            border: Border.all(color: on ? p.acc : p.bd2),
            borderRadius: BorderRadius.circular(BCTokens.radiusInput),
          ),
          child: Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  n['id']!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: BCTokens.label.copyWith(color: p.ink),
                ),
              ),
            ],
          ),
        ),
        Text(
          n['title'] ?? '',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: BCTokens.chip.copyWith(color: p.ink2),
        ),
      ],
    );
  }
}

class _DepPainter extends CustomPainter {
  _DepPainter({required this.edges, required this.color, required this.accent});
  final List<(Offset, Offset, bool)> edges;
  final Color color;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (from, to, critical) in edges) {
      final paint = Paint()
        ..color = critical ? accent : color
        ..style = PaintingStyle.stroke
        ..strokeWidth = critical ? 2.2 : 1.4;
      final mid = (from.dx + to.dx) / 2;
      canvas.drawPath(
        Path()
          ..moveTo(from.dx, from.dy)
          ..cubicTo(mid, from.dy, mid, to.dy, to.dx, to.dy)
          ..moveTo(to.dx - 5, to.dy - 4)
          ..lineTo(to.dx, to.dy)
          ..lineTo(to.dx - 5, to.dy + 4),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _DepPainter old) =>
      old.edges != edges || old.color != color || old.accent != accent;
}
// END_HUB_DEP_GRAPH

class HubColumn extends StatelessWidget {
  const HubColumn({super.key, required this.children, this.gap = 8});
  final List<Widget> children;
  final double gap;
  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          children[i],
          if (i < children.length - 1) SizedBox(height: gap),
        ],
      ],
    );
  }
}

class HubRowWrap extends StatelessWidget {
  const HubRowWrap({super.key, required this.children, this.gap = 8});
  final List<Widget> children;
  final double gap;
  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: gap,
      runSpacing: gap,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: children,
    );
  }
}

class HubGrid extends StatelessWidget {
  const HubGrid({
    super.key,
    required this.children,
    this.columns = 2,
    this.gap = 8,
  });
  final List<Widget> children;
  final int columns;
  final double gap;
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = columns < 1 ? 1 : columns;
        final totalGap = gap * (cols - 1);
        final w = constraints.maxWidth.isFinite
            ? (constraints.maxWidth - totalGap) / cols
            : 160.0;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [for (final c in children) SizedBox(width: w, child: c)],
        );
      },
    );
  }
}

class HubList extends StatelessWidget {
  const HubList({super.key, required this.children, this.gap = 8});
  final List<Widget> children;
  final double gap;
  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      shrinkWrap: true,
      primary: false,
      itemCount: children.length,
      separatorBuilder: (_, _) => SizedBox(height: gap),
      itemBuilder: (_, i) => children[i],
    );
  }
}
