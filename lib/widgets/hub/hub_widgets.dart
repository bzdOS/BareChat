// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_HUB_WIDGETS
/// purpose: Pure render widgets for the hub rfw vocabulary (step 1).
/// input: data args + callbacks; no hub logic, no data fetching.
/// output: Flutter widgets registered in hub_widget_library.dart.
/// usedBy: [hub_widget_library.dart, rfw host]
/// END_HUB_WIDGETS

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:flutter/material.dart';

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

class HubTaskCard extends StatelessWidget {
  const HubTaskCard({
    super.key,
    required this.id,
    required this.title,
    required this.priority,
    this.assignee,
    this.dep,
    this.live = false,
    this.onOpen,
  });

  final String id;
  final String title;
  final String priority;
  final String? assignee;
  final String? dep;
  final bool live;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).brightness == Brightness.dark
        ? BCTokens.dark
        : BCTokens.light;
    final prColor = switch (priority) {
      'high' => p.red,
      'med' => p.amber,
      _ => p.slate,
    };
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
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(color: prColor, shape: BoxShape.circle),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: title.isEmpty
                      ? const SizedBox.shrink()
                      : Text(
                          title,
                          style: BCTokens.itemTitle.copyWith(color: p.ink),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                ),
                if (live)
                  Container(
                    width: 6,
                    height: 6,
                    margin: const EdgeInsets.only(left: 6),
                    decoration: BoxDecoration(color: p.acc, shape: BoxShape.circle),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(id, style: BCTokens.meta.copyWith(color: p.ink3)),
                if (assignee != null && assignee!.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      assignee!,
                      style: BCTokens.chip.copyWith(color: p.ink2),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                if (dep != null && dep!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Icon(Icons.link, size: 12, color: p.ink3),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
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
    final p = Theme.of(context).brightness == Brightness.dark
        ? BCTokens.dark
        : BCTokens.light;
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
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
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

class HubJournalRow extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final p = Theme.of(context).brightness == Brightness.dark
        ? BCTokens.dark
        : BCTokens.light;
    final c = _toneColor(p, tone ?? switch (kind) {
      'решение' => 'violet',
      'факт' => 'blue',
      'урок' => 'amber',
      'сделано' => 'acc',
      _ => 'slate',
    });
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 3),
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: c, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 72,
              child: Text(kind, style: BCTokens.chip.copyWith(color: c)),
            ),
            Expanded(child: Text(text, style: BCTokens.bodySmall.copyWith(color: p.ink))),
            if (time != null && time!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(time!, style: BCTokens.meta.copyWith(color: p.ink3)),
              ),
          ],
        ),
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
    this.onTap,
  });

  final String name;
  final String state; // working|waiting|gone
  final String kind; // agent|role
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).brightness == Brightness.dark
        ? BCTokens.dark
        : BCTokens.light;
    final dot = switch (state) {
      'working' => p.acc,
      'waiting' => p.amber,
      _ => p.slate,
    };
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(BCTokens.radiusPill),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: p.sur2,
          border: Border.all(color: p.bd),
          borderRadius: BorderRadius.circular(BCTokens.radiusPill),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(width: 7, height: 7, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
            const SizedBox(width: 6),
            Text(name, style: BCTokens.chip.copyWith(color: p.ink)),
            const SizedBox(width: 4),
            Text(kind, style: BCTokens.chip.copyWith(color: p.ink3)),
          ],
        ),
      ),
    );
  }
}

class HubPresenceStrip extends StatelessWidget {
  const HubPresenceStrip({super.key, required this.people, this.onSelect});

  final List<Map<String, Object?>> people;
  final void Function(String name)? onSelect;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).brightness == Brightness.dark
        ? BCTokens.dark
        : BCTokens.light;
    if (people.isEmpty) {
      return Text('—', style: BCTokens.bodySmall.copyWith(color: p.ink3));
    }
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final person in people)
          HubPresencePill(
            name: (person['name'] ?? '').toString(),
            state: (person['state'] ?? 'gone').toString(),
            kind: (person['kind'] ?? 'agent').toString(),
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
    final p = Theme.of(context).brightness == Brightness.dark
        ? BCTokens.dark
        : BCTokens.light;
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
            Icon(Icons.sync, size: 12, color: c),
            const SizedBox(width: 4),
            Text(label, style: BCTokens.chip.copyWith(color: c)),
          ],
        ),
      ),
    );
  }
}

class HubLawsCard extends StatelessWidget {
  const HubLawsCard({super.key, required this.laws, this.onOpen});

  final List<String> laws;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).brightness == Brightness.dark
        ? BCTokens.dark
        : BCTokens.light;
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
            Text('Законы', style: BCTokens.label.copyWith(color: p.ink)),
            const SizedBox(height: 6),
            for (var i = 0; i < laws.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '${i + 1}. ${laws[i]}',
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
  const HubMetricSpark({super.key, required this.values, this.label, this.tone});

  final List<double> values;
  final String? label;
  final String? tone;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).brightness == Brightness.dark
        ? BCTokens.dark
        : BCTokens.light;
    final c = _toneColor(p, tone ?? 'acc');
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: p.sur,
        border: Border.all(color: p.bd),
        borderRadius: BorderRadius.circular(BCTokens.radiusCard),
      ),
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
            child: CustomPaint(painter: _SparkPainter(values: values, color: c)),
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
    final dx = values.length == 1 ? size.width : size.width / (values.length - 1);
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
  const HubTaskStepper({super.key, required this.steps, required this.currentIndex});

  final List<String> steps;
  final int currentIndex;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).brightness == Brightness.dark
        ? BCTokens.dark
        : BCTokens.light;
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
            Container(width: 18, height: 2, color: i < currentIndex ? p.acc : p.bd2),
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
              ? Icon(Icons.check, size: 9, color: palette.accInk)
              : null,
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: BCTokens.chip.copyWith(color: current ? palette.ink : palette.ink3),
        ),
      ],
    );
  }
}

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
    return Wrap(spacing: gap, runSpacing: gap, crossAxisAlignment: WrapCrossAlignment.center, children: children);
  }
}

class HubGrid extends StatelessWidget {
  const HubGrid({super.key, required this.children, this.columns = 2, this.gap = 8});
  final List<Widget> children;
  final int columns;
  final double gap;
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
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
    });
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
