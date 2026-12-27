// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/widgets/hub/hub_report_widgets.dart
// purpose: the hub page's report parts: review marks of a card, the tempo line,
//   the plate of machines and the two report buttons with their window.
// intent: every number comes from the view package or the sync state; a part
//   with no data is not built, so nothing is drawn for it.
// END_AI_HEADER

part of 'hub_widgets.dart';

/// purpose: one mark per project that must rule: agreed, objected, not heard.
class HubReviewMarks extends StatelessWidget {
  const HubReviewMarks(this.checks, {super.key});

  final List<String> checks;

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    final agreed = checks.where((c) => c == 'agree').length;
    final objected = checks.where((c) => c == 'object').length;
    return Semantics(
      identifier: HubOverviewIds.reviewMarks,
      container: true,
      label:
          Localizations.of<L10n>(
            context,
            L10n,
          )?.hubReviewMarks(agreed, objected, checks.length) ??
          '$agreed / $objected / ${checks.length}',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final check in checks)
            BCIcon(
              switch (check) {
                'agree' => BCIcons.checkCircle,
                'object' => BCIcons.xCircle,
                _ => BCIcons.circle,
              },
              size: 14,
              color: switch (check) {
                'agree' => p.acc,
                'object' => p.red,
                _ => p.slate,
              },
            ),
        ],
      ),
    );
  }
}

/// purpose: closed of all, closed a day over the last [span] days, and the days.
class HubTempoLine extends StatelessWidget {
  const HubTempoLine({
    super.key,
    required this.closed,
    required this.total,
    required this.perDay,
    required this.span,
    required this.days,
    this.compact = false,
  });

  final int closed;
  final int total;
  final String perDay;

  /// The days [perDay] is counted over.
  final int span;
  final List<double> days;

  /// A small graph with a short caption, for a row beside the project's name.
  /// The caption names the days only when they are less than a week.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    final full =
        l10n?.hubTempo(closed, total, perDay, span) ??
        '$closed / $total · $perDay';
    return Semantics(
      identifier: HubOverviewIds.tempo,
      container: true,
      label: compact ? full : null,
      excludeSemantics: compact,
      child: compact
          ? SizedBox(
              width: 190,
              child: HubMetricSpark(
                values: days,
                framed: false,
                label: span < 7
                    ? l10n?.hubTempoShortSince(closed, total, perDay, span)
                    : l10n?.hubTempoShort(closed, total, perDay),
              ),
            )
          : HubMetricSpark(values: days, label: full),
    );
  }
}

/// purpose: how many machines wrote this hub lately and when the last exchange
///   got through, as a plate.
class HubMachinesPlate extends StatelessWidget {
  const HubMachinesPlate(this.count, this.exchangedAt, {super.key});

  final int count;

  /// Unix seconds of the last exchange.
  final int exchangedAt;

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    final time = formatTimestamp(
      exchangedAt * 1000,
      Localizations.maybeLocaleOf(context),
    );
    return Semantics(
      identifier: HubOverviewIds.machines,
      container: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: p.accSoft,
          borderRadius: BorderRadius.circular(BCTokens.radiusCard),
        ),
        child: Row(
          children: [
            BCIcon(BCIcons.tree, size: 16, color: p.acc2),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n?.hubMachines(count) ?? 'git · $count',
                    style: BCTokens.label.copyWith(color: p.acc2),
                  ),
                  Text(
                    l10n?.hubExchanged(time) ?? time,
                    style: BCTokens.meta.copyWith(color: p.ink2),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// purpose: a button that opens a report's lines in a window.
class HubDigestButton extends StatelessWidget {
  const HubDigestButton({
    super.key,
    required this.semanticsId,
    required this.icon,
    required this.title,
    required this.lines,
  });

  final String semanticsId;
  final BCGlyph icon;
  final String title;
  final List<String> lines;

  @override
  Widget build(BuildContext context) => Semantics(
    identifier: semanticsId,
    button: true,
    child: OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: _palette(context).ink,
        side: BorderSide(color: _palette(context).bd),
      ),
      icon: BCIcon(icon, size: 16),
      onPressed: () => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 480,
            child: ListView(
              addAutomaticKeepAlives: false,
              shrinkWrap: true,
              children: [
                for (final line in lines)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(line),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(MaterialLocalizations.of(context).closeButtonLabel),
            ),
          ],
        ),
      ),
      label: Text(title),
    ),
  );
}
