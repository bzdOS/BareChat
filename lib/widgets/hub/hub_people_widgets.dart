// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/widgets/hub/hub_people_widgets
// purpose: Who is on the hub and what was written there: presence pills and
//   their strip, journal rows and the list both journal places draw.
// intent: a fleet hub has a hundred and more participants and service kinds in
//   its journal: the strip keeps two lines, a kind is never lost in a general
//   word.
// END_AI_HEADER

part of 'hub_widgets.dart';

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

/// The reader's word for a kind of journal line; null for a kind the hub does
/// not have, which is then shown as it came.
String? hubKindWord(L10n? l10n, String kind) => switch (kind) {
  'task' => l10n?.hubKindTask,
  'note' => l10n?.hubKindNote,
  'decision' => l10n?.hubKindDecision,
  'fact' => l10n?.hubKindFact,
  'lesson' => l10n?.hubKindLesson,
  'done' => l10n?.hubKindDone,
  'blocked' => l10n?.hubKindBlocked,
  'need' => l10n?.hubKindNeed,
  'verdict' => l10n?.hubKindVerdict,
  'handoff' => l10n?.hubKindHandoff,
  'broken' => l10n?.hubKindBroken,
  _ => null,
};

/// A journal stamp as local time: unix seconds, or the hub's `yyyy-MM-dd HH:mm`
/// in UTC; anything else as it came.
String? hubJournalTime(BuildContext context, Object? time, Object? ts) {
  final locale = Localizations.maybeLocaleOf(context);
  if (time is String) {
    if (!RegExp(r'^\d{4}-\d\d-\d\d[ T]\d\d:\d\d(:\d\d)?$').hasMatch(time)) {
      return time;
    }
    final at = DateTime.tryParse('${time}Z');
    return at == null
        ? time
        : formatTimestamp(at.millisecondsSinceEpoch, locale);
  }
  return ts is num ? formatTimestamp((ts * 1000).round(), locale) : null;
}

/// purpose: one raw journal entry (`kind`, `text`, `time`|`ts`, `tone`,
///   `agent`) as its row. [by] puts the writer before the text.
HubJournalRow hubJournalRow(
  BuildContext context,
  Map<Object?, Object?> entry, {
  bool by = false,
  VoidCallback? onTap,
}) {
  final l10n = Localizations.of<L10n>(context, L10n);
  final kind = '${entry['kind'] ?? ''}';
  final text = '${entry['text'] ?? ''}';
  // the package's word for the kind: a language map, or already picked
  final word = switch (entry['kindWord']) {
    final Map<Object?, Object?> words =>
      words[Localizations.maybeLocaleOf(context)?.languageCode] ?? words['en'],
    final said => said,
  };
  return HubJournalRow(
    kind: word is String ? word : hubKindWord(l10n, kind) ?? kind,
    text: by && entry['agent'] is String ? '${entry['agent']} · $text' : text,
    time: hubJournalTime(context, entry['time'], entry['ts']),
    tone:
        entry['tone'] as String? ??
        switch (kind) {
          'blocked' || 'broken' => 'red',
          'need' => 'amber',
          'decision' || 'verdict' => 'blue',
          'lesson' || 'handoff' => 'violet',
          'done' => 'acc',
          _ => 'slate',
        },
    onTap: onTap,
  );
}

/// purpose: the journal's rows, the newest line first (the entries come oldest
///   first). The board's panel and the journal window both draw this. With
///   [lazy] it scrolls by itself and builds only the lines in sight.
class HubJournalList extends StatelessWidget {
  const HubJournalList(
    this.entries, {
    super.key,
    this.lazy = false,
    this.by = false,
    this.onTaps,
  });

  final List<Map<Object?, Object?>> entries;
  final bool lazy;
  final bool by;

  /// The plugin's own answer to a tap on a line, in the entries' order.
  final List<VoidCallback?>? onTaps;

  Widget _row(BuildContext context, int i) =>
      hubJournalRow(context, entries[i], by: by, onTap: onTaps?[i]);

  @override
  Widget build(BuildContext context) {
    if (lazy) {
      return ListView.builder(
        addAutomaticKeepAlives: false,
        shrinkWrap: true,
        itemCount: entries.length,
        itemBuilder: (context, i) => _row(context, entries.length - 1 - i),
      );
    }
    return Column(
      verticalDirection: VerticalDirection.up,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [for (var i = 0; i < entries.length; i++) _row(context, i)],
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
            Semantics(
              // without a state word the colour alone would say it
              label: stateText == null && state == 'gone'
                  ? Localizations.of<L10n>(context, L10n)?.presenceAway
                  : null,
              child: Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
              ),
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

  /// Working first, then waiting, then the rest, each group as it came.
  List<Map<String, Object?>> get _ordered {
    int rank(Map<String, Object?> person) => switch (person['state']) {
      'working' => 0,
      'waiting' => 1,
      _ => 2,
    };
    final groups = <List<Map<String, Object?>>>[[], [], []];
    for (final person in people) {
      groups[rank(person)].add(person);
    }
    return [...groups[0], ...groups[1], ...groups[2]];
  }

  Widget _pill(Map<String, Object?> person) => HubPresencePill(
    name: (person['name'] ?? '').toString(),
    state: (person['state'] ?? 'gone').toString(),
    kind: (person['kind'] ?? 'agent').toString(),
    stateText: stateText?.call((person['state'] ?? '').toString()),
    onTap: onSelect == null
        ? null
        : () => onSelect!((person['name'] ?? '').toString()),
  );

  /// Everyone, over the page: the board under the strip keeps its height.
  Future<void> _showAll(
    BuildContext context,
    List<Map<String, Object?>> everyone,
  ) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('${title ?? ''} · ${everyone.length}'),
      content: SizedBox(
        width: 420,
        child: Semantics(
          identifier: HubOverviewIds.presenceAll,
          container: true,
          explicitChildNodes: true,
          child: ListView.builder(
            addAutomaticKeepAlives: false,
            shrinkWrap: true,
            itemCount: everyone.length,
            itemBuilder: (context, i) => Align(
              alignment: AlignmentDirectional.centerStart,
              child: _pill(everyone[i]),
            ),
          ),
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

  @override
  Widget build(BuildContext context) {
    final p = _palette(context);
    if (people.isEmpty) {
      return Text('—', style: BCTokens.bodySmall.copyWith(color: p.ink2));
    }
    final everyone = _ordered;
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return LayoutBuilder(
      builder: (context, size) {
        const gap = 18.0;
        // as many equal places in a line as fit; two lines of them hold the
        // title, the first people and the way to the rest
        final places = size.maxWidth.isFinite
            ? ((size.maxWidth + gap) / (190 * scale + gap)).floor().clamp(1, 12)
            : 4;
        final place = size.maxWidth.isFinite
            ? (size.maxWidth - (places - 1) * gap) / places
            : 190 * scale;
        final most = places * 2 - 2 < 4 ? 4 : places * 2 - 2;
        // "one more" would take the place of the one it hides
        final shown = everyone.length <= most + 1 ? everyone.length : most;
        Widget bounded(Widget child) => ConstrainedBox(
          constraints: BoxConstraints(maxWidth: place),
          child: child,
        );
        return Wrap(
          spacing: gap,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (title case final text?)
              Text(
                text.toUpperCase(),
                style: BCTokens.caption.copyWith(color: p.ink2),
              ),
            // by the title: in sight also where the strip scrolls sideways
            if (shown < everyone.length)
              Semantics(
                identifier: HubOverviewIds.presenceMore,
                button: true,
                // as high as a pill, so the strip is as high with it
                child: InkWell(
                  onTap: () => _showAll(context, everyone),
                  borderRadius: BorderRadius.circular(BCTokens.radiusPill),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Text(
                      Localizations.of<L10n>(
                            context,
                            L10n,
                          )?.hubPresenceMore(everyone.length - shown) ??
                          '+${everyone.length - shown}',
                      style: BCTokens.label.copyWith(color: p.acc),
                    ),
                  ),
                ),
              ),
            for (final person in everyone.take(shown)) bounded(_pill(person)),
          ],
        );
      },
    );
  }
}
