// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/emoji_data.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

class BCEmojiPicker extends StatefulWidget {
  final void Function(String emoji) onSelected;
  final bool reactionsOnly; // Show recent + common reactions, no categories

  /// REQ-EMOJI-019 (#194 etc.): the body of the message this picker is
  /// reacting to, if any — null when this picker is used for plain emoji
  /// insertion into the composer (chat_view.dart's `_showEmojiPicker`),
  /// which isn't reacting to any specific message. When set, [_frequentReactions]
  /// leads with content-based suggestions (see [withContextualReactions])
  /// instead of usage-frequency alone.
  final String? reactingToBody;
  const BCEmojiPicker({
    super.key,
    required this.onSelected,
    this.reactionsOnly = false,
    this.reactingToBody,
  });

  @override
  BCEmojiPickerState createState() => BCEmojiPickerState();
}

class BCEmojiPickerState extends State<BCEmojiPicker> {
  final _searchCtrl = TextEditingController();
  String _query = '';
  String _selectedCategory = emojiCategories.keys.first;
  List<String> _recent = [];
  int _gridIndex = 0;
  bool _previewDismissed = false;

  /// Fallback defaults for the reactions row, used to backfill a new
  /// user's still-empty usage history (see [_frequentReactions]) — not
  /// shown on their own once real usage exists (REQ-EMOJI-001).
  static const _defaultReactionFallback = [
    '👍',
    '❤️',
    '😂',
    '😮',
    '😢',
    '🙏',
    '🔥',
    '👏',
    '🎉',
    '💯',
  ];

  /// REQ-EMOJI-001/REQ-EMOJI-019: the reactionsOnly picker's top row —
  /// content-based suggestions from [widget.reactingToBody] first (when
  /// reacting to a specific message), backfilled by how often *this* user
  /// has actually reacted with each emoji, not a fixed "common reactions"
  /// list.
  List<String> get _frequentReactions => withContextualReactions(
    widget.reactingToBody,
    AppState().frequentReactions(_defaultReactionFallback),
  );

  @override
  void initState() {
    super.initState();
    _recent = List.of(AppState().recentEmoji);
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<String> get _filtered {
    if (_query.isEmpty) return emojiCategories[_selectedCategory] ?? [];
    return searchEmojis(_query);
  }

  void _pick(String emoji) {
    AppState().addRecentEmoji(emoji);
    setState(() => _recent = List.of(AppState().recentEmoji));
    widget.onSelected(emoji);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final emojis = widget.reactionsOnly
        ? (_query.isEmpty ? _frequentReactions : _filtered)
        : _filtered;
    final previewEmoji = _previewEmoji(emojis);
    return SizedBox(
      height: 420,
      child: Column(
        children: [
          _searchBar(theme),
          if (_query.isEmpty && !widget.reactionsOnly) _categoryTabs(theme),
          const Divider(height: 1),
          Expanded(child: _emojiGrid(theme, emojis)),
          if (previewEmoji != null &&
              !_previewDismissed &&
              !widget.reactionsOnly)
            _previewBar(theme, previewEmoji),
        ],
      ),
    );
  }

  Widget _searchBar(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: TextField(
        controller: _searchCtrl,
        decoration: InputDecoration(
          hintText: widget.reactionsOnly
              ? (maybeL10n(context)?.emojiPickerSearchReactionsHint ?? 'Search reactions...')
              : (maybeL10n(context)?.emojiPickerSearchEmojiHint ?? 'Search emoji...'),
          prefixIcon: const BCIcon(BCIcons.search, size: 20),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 8),
        ),
        onChanged: (v) => setState(() {
          _query = v;
          _gridIndex = 0;
        }),
      ),
    );
  }

  /// The name of an [emojiCategories] key in the interface language; a key
  /// with no translation (none today) is shown as it is.
  String _categoryLabel(String category) {
    final l10n = maybeL10n(context);
    return switch (category) {
      'Smileys' => l10n?.emojiCategorySmileys,
      'Gestures' => l10n?.emojiCategoryGestures,
      'People' => l10n?.emojiCategoryPeople,
      'Animals' => l10n?.emojiCategoryAnimals,
      'Food' => l10n?.emojiCategoryFood,
      'Travel' => l10n?.emojiCategoryTravel,
      'Symbols' => l10n?.emojiCategorySymbols,
      _ => null,
    } ?? category;
  }

  Widget _categoryTabs(ThemeData theme) {
    final keys = emojiCategories.keys.toList();
    return SizedBox(
      height: 36,
      child: ListView.builder(
        addAutomaticKeepAlives: false,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        itemCount: keys.length,
        itemBuilder: (ctx, i) {
          final cat = keys[i];
          final selected = cat == _selectedCategory;
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: ChoiceChip(
              label: Text(
                '${emojiCategories[cat]!.first} ${emojiCategories[cat]!.length}',
                style: const TextStyle(fontSize: 16),
              ),
              selected: selected,
              onSelected: (_) => setState(() {
                _selectedCategory = cat;
                _gridIndex = 0;
              }),
              visualDensity: VisualDensity.compact,
            ),
          );
        },
      ),
    );
  }

  Widget _emojiGrid(ThemeData theme, List<String> emojis) {
    final showRecent =
        !widget.reactionsOnly && _query.isEmpty && _recent.isNotEmpty;
    final Widget grid;
    if (showRecent) {
      grid = ListView(
        children: [
          Row(
            children: [
              Expanded(child: _sectionLabel(theme, (maybeL10n(context)?.emojiPickerRecentlyUsed ?? 'Recently used'))),
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: IconButton(
                  icon: const BCIcon(BCIcons.x, size: 16),
                  tooltip: (maybeL10n(context)?.emojiPickerClearRecent ?? 'Clear recent'),
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    AppState().clearRecentEmoji();
                    setState(() {
                      _recent = List.of(AppState().recentEmoji);
                      _gridIndex = 0;
                    });
                  },
                ),
              ),
            ],
          ),
          _grid(theme, _recent, 24, active: false),
          if (emojis.isNotEmpty) ...[
            _sectionLabel(
              theme,
              emojiCategories.keys.contains(_selectedCategory)
                  ? _categoryLabel(_selectedCategory)
                  : '',
            ),
            _grid(theme, emojis, 24),
          ],
        ],
      );
    } else if (emojis.isEmpty) {
      grid = Center(
        child: Text(
          (maybeL10n(context)?.emojiPickerNoResults ?? 'No emoji found'),
          style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
        ),
      );
    } else {
      grid = _grid(theme, emojis, widget.reactionsOnly ? 28 : 24);
    }
    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) => _onGridKey(node, event, emojis),
      child: grid,
    );
  }

  KeyEventResult _onGridKey(
    FocusNode node,
    KeyEvent event,
    List<String> emojis,
  ) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        if (emojis.isNotEmpty)
          setState(
            () => _gridIndex = (_gridIndex + 8).clamp(0, emojis.length - 1),
          );
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp:
        if (emojis.isNotEmpty)
          setState(
            () => _gridIndex = (_gridIndex - 8).clamp(0, emojis.length - 1),
          );
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowRight:
        if (emojis.isNotEmpty)
          setState(
            () => _gridIndex = (_gridIndex + 1).clamp(0, emojis.length - 1),
          );
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowLeft:
        if (emojis.isNotEmpty)
          setState(
            () => _gridIndex = (_gridIndex - 1).clamp(0, emojis.length - 1),
          );
        return KeyEventResult.handled;
      case LogicalKeyboardKey.enter:
        if (emojis.isNotEmpty)
          _pick(emojis[_gridIndex.clamp(0, emojis.length - 1)]);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.escape:
        Navigator.maybePop(context);
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  Widget _sectionLabel(ThemeData theme, String title) {
    if (title.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _grid(
    ThemeData theme,
    List<String> emojis,
    double fontSize, {
    bool active = true,
  }) {
    return GridView.builder(
      addAutomaticKeepAlives: false,
      padding: const EdgeInsets.all(8),
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 8,
        mainAxisSpacing: 2,
        crossAxisSpacing: 2,
      ),
      itemCount: emojis.length,
      itemBuilder: (ctx, i) {
        final highlighted = active && i == _gridIndex;
        // REQ-THEME-019: deliberately NOT converted to Semantics(button)/
        // Material/InkWell — unlike the other bare GestureDetectors this
        // sweep fixes, this grid already has a complete, independent
        // keyboard path: the enclosing `Focus` in `_emojiGrid` above
        // (`autofocus: true`, `onKeyEvent: _onGridKey`) implements a
        // roving-highlight scheme (arrow keys move `_gridIndex`, Enter
        // picks the highlighted emoji, Escape closes the picker) — the
        // standard accessible pattern for a large grid of same-sized
        // items, the same one a native combobox/listbox uses, chosen
        // instead of per-item Tab stops specifically because an emoji
        // picker can hold hundreds of items. Converting each cell to its
        // own focusable InkWell would not add any missing keyboard
        // capability (every emoji is already keyboard-reachable via arrow
        // keys + Enter, see test/barechat/emoji_picker_focus_test.dart and
        // this pass's own emoji_picker_grid_keyboard_test.dart) — it would
        // instead bolt on hundreds of extra Tab stops that fragment the
        // existing scheme and create two different, disagreeing notions of
        // "current cell" (the arrow-key `_gridIndex` highlight vs. the
        // OS's own Tab focus ring). Left as a bare, mouse/touch-only
        // GestureDetector for a reason, not an oversight. See
        // REQ-THEME-019.
        return GestureDetector(
          onTap: () => _pick(emojis[i]),
          child: Container(
            alignment: Alignment.center,
            decoration: highlighted
                ? BoxDecoration(
                    color: theme.colorScheme.primary.withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: theme.colorScheme.primary),
                  )
                : null,
            child: Text(emojis[i], style: TextStyle(fontSize: fontSize)),
          ),
        );
      },
    );
  }

  String? _previewEmoji(List<String> emojis) {
    if (emojis.isEmpty) return null;
    return emojis[_gridIndex.clamp(0, emojis.length - 1)];
  }

  String? _emojiName(String emoji) {
    final keywords = emojiKeywords[emoji];
    if (keywords == null || keywords.isEmpty) return null;
    return ':${keywords.first}:';
  }

  Widget _previewBar(ThemeData theme, String emoji) {
    final name = _emojiName(emoji);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
        border: Border(top: BorderSide(color: theme.dividerColor)),
      ),
      child: Row(
        children: [
          Text(emoji, style: const TextStyle(fontSize: 22)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              name ?? emoji,
              style: TextStyle(
                fontSize: 13,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          IconButton(
            icon: const BCIcon(BCIcons.x, size: 16),
            tooltip: (maybeL10n(context)?.chatViewHidePreviewLabel ?? 'Hide preview'),
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() => _previewDismissed = true),
          ),
        ],
      ),
    );
  }
}
