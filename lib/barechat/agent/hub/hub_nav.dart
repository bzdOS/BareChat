// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/agent/hub/hub_nav.dart
// purpose: the hub page's entries beside the projects: laws, journal and
//   resources, as rows of the side list or chips on a narrow screen.
// intent: a number stands only where the core gives it: the journal comes as
//   a tail, so it has none.
// END_AI_HEADER

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart' show HubJournalList;
import 'package:flutter/material.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// purpose: the lines of the laws and of the journal in a view package; null
///   when the view has no such part.
List<String>? hubViewLines(Object? widgets, String type) {
  if (widgets is! List) return null;
  for (final entry in widgets) {
    if (entry is! Map || entry['type'] != type) continue;
    final data = entry['data'];
    if (data is! Map) return null;
    final rows = data['laws'] ?? data['entries'];
    if (rows is! List) return null;
    return [
      for (final row in rows)
        if (row is Map)
          [row['agent'], row['text']].whereType<String>().join(' · ')
        else
          '$row',
    ];
  }
  return null;
}

/// purpose: the journal's entries as they came; null when the view has no
///   journal.
List<Map<Object?, Object?>>? hubViewEntries(Object? widgets) {
  if (widgets is! List) return null;
  for (final entry in widgets) {
    if (entry is! Map || entry['type'] != 'JournalRow') continue;
    final data = entry['data'];
    final rows = data is Map ? data['entries'] : null;
    return rows is List
        ? rows.whereType<Map<Object?, Object?>>().toList()
        : null;
  }
  return null;
}

class HubNav extends StatelessWidget {
  const HubNav({
    super.key,
    required this.wide,
    required this.laws,
    required this.journal,
    required this.resources,
    required this.onResources,
    this.bar = false,
  });

  /// Buttons in the page's header, for a window too low for rows under the
  /// project list.
  final bool bar;

  /// Rows of the side list, else chips.
  final bool wide;
  final List<String>? laws;
  final List<Map<Object?, Object?>>? journal;

  /// Resource cards of the hub; null without the resources part.
  final int? resources;
  final VoidCallback onResources;

  Future<void> _show(
    BuildContext context,
    String title,
    String said,
    Widget lines,
  ) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 520,
        child: Semantics(
          identifier: HubOverviewIds.navLines,
          container: true,
          label: said,
          child: ExcludeSemantics(child: lines),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
      ],
    ),
  );

  void _showLaws(BuildContext context, String title, List<String> lines) =>
      _show(
        context,
        title,
        lines.join('\n'),
        ListView(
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
      );

  void _showJournal(
    BuildContext context,
    String title,
    List<Map<Object?, Object?>> entries,
  ) => _show(
    context,
    title,
    [
      for (final e in entries.reversed)
        [e['kind'], e['agent'], e['text']].whereType<String>().join(' · '),
    ].join('\n'),
    HubJournalList(entries, lazy: true, by: true),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final entries = [
      if (laws case final lines? when lines.isNotEmpty)
        (
          HubOverviewIds.navLaws,
          BCIcons.scale,
          l10n.hubLaws,
          lines.length as int?,
          () => _showLaws(context, l10n.hubLaws, lines),
        ),
      if (journal case final lines? when lines.isNotEmpty)
        (
          HubOverviewIds.navJournal,
          BCIcons.book,
          l10n.hubNavJournal,
          null,
          () => _showJournal(context, l10n.hubNavJournal, lines),
        ),
      if (resources case final count?)
        (
          HubOverviewIds.navResources,
          BCIcons.network,
          l10n.hubNavResources,
          count as int?,
          onResources,
        ),
    ];
    if (entries.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    if (bar) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (id, icon, name, count, open) in entries)
            Semantics(
              identifier: id,
              button: true,
              child: IconButton(
                tooltip: count == null ? name : '$name · $count',
                icon: BCIcon(icon, size: 20),
                onPressed: open,
              ),
            ),
        ],
      );
    }
    if (!wide) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final (id, icon, name, count, open) in entries)
              Semantics(
                identifier: id,
                button: true,
                child: ActionChip(
                  avatar: BCIcon(icon, size: 16),
                  label: Text(count == null ? name : '$name · $count'),
                  onPressed: open,
                ),
              ),
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Divider(height: 1),
        for (final (id, icon, name, count, open) in entries)
          Semantics(
            identifier: id,
            button: true,
            child: InkWell(
              onTap: open,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 9,
                ),
                child: Row(
                  children: [
                    BCIcon(
                      icon,
                      size: 16,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: Text(name)),
                    if (count != null)
                      Text(
                        '$count',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
