// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: Instagram-style horizontal stories bar (Stories feature,
/// REQ-CHAT-016's "view a story" half) — one ring-avatar per author with an
/// active story from `BareChatBackend().storyFeed()`, a colored ring while
/// unseen and a dimmed one once viewed, plus a leading "add your own story"
/// slot. Tapping an avatar pushes [StoryViewerScreen] full-screen.
///
/// ── Backend-contract note (read before touching the `dynamic` calls) ──
/// `BareChatBackend().storyFeed()` is being built in parallel by a sibling
/// worktree (the backend block) and does not exist on `BareChatBackend` in
/// *this* worktree yet, so a normal static reference wouldn't compile here.
/// [_defaultFeedLoader] goes through a `dynamic` cast specifically so this
/// file compiles today and starts working the moment that method lands in
/// `barechat_backend.dart` — no adapter needed if the shape matches the
/// expected contract, and no edits to that shared, actively-changing
/// file from this worktree (which would just be a guaranteed merge
/// conflict for no benefit). If the real method's name/shape ends up
/// slightly different, this is the one spot to adjust.
/// Widget tests never exercise that path: they inject [StoriesBar.feedLoader]
/// instead — see test/barechat/stories_bar_test.dart.
///
/// ── Visibility gate ──
/// This widget checks `AppState().boolOf(SettingKeys.storiesEnabled)` itself and
/// renders nothing (`SizedBox.shrink()`) when the setting is off (default:
/// off, since 'storiesEnabled' isn't in kSettings yet — REQ-MISC-018's
/// settings UI is a sibling block's job). Callers can therefore embed
/// `StoriesBar(...)` unconditionally without checking the flag themselves.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show StoriesBarIds, StoriesBarKeys;
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:barechat/barechat/ui/story_viewer.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// One entry of `storyFeed()`'s `authors` array.
class StoryAuthor {
  final String roomId;
  final String userId;
  final String? displayName;
  final String? avatarUrl;
  final int latestTs;
  final bool hasUnseen;

  const StoryAuthor({
    required this.roomId,
    required this.userId,
    this.displayName,
    this.avatarUrl,
    this.latestTs = 0,
    this.hasUnseen = false,
  });

  factory StoryAuthor.fromJson(Map<String, dynamic> json) => StoryAuthor(
    roomId: json['room_id']?.toString() ?? '',
    userId: json['user_id']?.toString() ?? '',
    displayName: json['display_name']?.toString(),
    avatarUrl: json['avatar_url']?.toString(),
    latestTs: (json['latest_ts'] as num?)?.toInt() ?? 0,
    hasUnseen: json['has_unseen'] == true,
  );

  String get label => displayName?.isNotEmpty == true ? displayName! : userId;
}

typedef StoryFeedLoader = Future<List<dynamic>> Function();

/// Ring styling for one avatar slot: a two-color gradient while unseen, a
/// flat muted color once seen. Pulled out as a pure function so seen/unseen
/// styling is unit-testable without walking the widget tree.
BoxDecoration storyRingDecoration(ColorScheme colorScheme, bool hasUnseen) {
  return BoxDecoration(
    shape: BoxShape.circle,
    gradient: hasUnseen
        ? LinearGradient(colors: [colorScheme.tertiary, colorScheme.primary])
        : null,
    color: hasUnseen ? null : colorScheme.outlineVariant,
  );
}

class StoriesBar extends StatefulWidget {
  /// Slot 0 ("+ Your story"). Null hides the slot entirely — a sibling
  /// block (composer) wires this to its own add-story flow; this widget
  /// only exposes the tap.
  final VoidCallback? onAddStory;

  /// Test/DI seam — defaults to the real backend call. See file doc comment.
  final StoryFeedLoader? feedLoader;

  /// Test/DI seam for what happens on avatar tap — defaults to pushing
  /// [StoryViewerScreen]. [index] is into the (unseen-first-order-agnostic)
  /// list this widget loaded, matching what the viewer needs as
  /// `initialIndex`.
  final void Function(
    BuildContext context,
    List<StoryAuthor> authors,
    int index,
  )?
  onOpenAuthor;

  final double avatarRadius;

  const StoriesBar({
    super.key,
    this.onAddStory,
    this.feedLoader,
    this.onOpenAuthor,
    this.avatarRadius = 30,
  });

  @override
  State<StoriesBar> createState() => _StoriesBarState();
}

class _StoriesBarState extends State<StoriesBar> {
  List<StoryAuthor> _authors = const [];
  bool _loading = true;
  final BareChatBackend _session = BareChatBackend.screen();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final raw = await (widget.feedLoader ?? _defaultFeedLoader)();
      final list = raw
          .whereType<Map>()
          .map((m) => StoryAuthor.fromJson(Map<String, dynamic>.from(m)))
          .toList();
      if (!mounted) return;
      setState(() {
        _authors = list;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      // Fails soft to an empty feed (still shows the "+ Your story" slot,
      // if any) rather than leaving the bar stuck loading forever.
      setState(() {
        _authors = const [];
        _loading = false;
      });
    }
  }

  Future<List<dynamic>> _defaultFeedLoader() async {
    // ignore: avoid_dynamic_calls — see file doc comment.
    final backend = _session as dynamic;
    final Object? result = await backend.storyFeed();
    return List<dynamic>.from(result as List);
  }

  Future<void> _open(int index) async {
    if (widget.onOpenAuthor != null) {
      widget.onOpenAuthor!(context, _authors, index);
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            StoryViewerScreen(authors: _authors, initialIndex: index),
      ),
    );
    // REQ-MISC-025: the viewer may have just deleted (or the sync loop may
    // have marked seen) something in the list this bar is showing — reload
    // the feed on return so a fully-deleted author's ring disappears right
    // away instead of waiting for the next unrelated rebuild/sync. Only the
    // real push path needs this: the `onOpenAuthor` DI seam above hands
    // control entirely to the caller (used only by tests), which owns its
    // own reload decision if it wants one.
    if (mounted) _load();
  }

  double get _barHeight => widget.avatarRadius * 2 + 52;

  @override
  Widget build(BuildContext context) {
    if (!AppState().boolOf(SettingKeys.storiesEnabled)) return const SizedBox.shrink();

    if (_loading) {
      return SizedBox(
        height: _barHeight,
        child: const Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }

    final hasAddSlot = widget.onAddStory != null;
    final itemCount = _authors.length + (hasAddSlot ? 1 : 0);
    if (itemCount == 0) return const SizedBox.shrink();

    return SizedBox(
      height: _barHeight,
      child: ListView.builder(
        addAutomaticKeepAlives: false,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        itemCount: itemCount,
        itemBuilder: (context, i) {
          if (hasAddSlot && i == 0) {
            return _AddStorySlot(
              radius: widget.avatarRadius,
              onTap: widget.onAddStory!,
            );
          }
          final authorIndex = i - (hasAddSlot ? 1 : 0);
          final author = _authors[authorIndex];
          return _StoryAvatarSlot(
            key: StoriesBarKeys.storyAvatar(author.roomId),
            author: author,
            radius: widget.avatarRadius,
            onTap: () => _open(authorIndex),
          );
        },
      ),
    );
  }
}

class _StoryAvatarSlot extends StatelessWidget {
  final StoryAuthor author;
  final double radius;
  final VoidCallback onTap;

  const _StoryAvatarSlot({
    super.key,
    required this.author,
    required this.radius,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final width = radius * 2 + 12;
    final label = author.hasUnseen
        ? '${author.label}, new story'
        : '${author.label}, story already viewed';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/
      // touch only, invisible to keyboard focus traversal despite being
      // the only way to open this author's story. Material + InkWell is
      // focusable and Enter/Space-activatable by default; the ring/avatar/
      // label column is excluded from semantics so its own inner
      // Semantics(label: ...) (same text as the outer label, left in place
      // unchanged rather than removed as dead weight) and the plain
      // caption Text below it don't duplicate into this node's label.
      child: Semantics(
        identifier: StoriesBarIds.storyAvatar,
        button: true,
        label: label,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            child: ExcludeSemantics(
              child: SizedBox(
                width: width,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Semantics(
                      label: label,
                      child: withSemanticsId(StoriesBarIds.storyRing, Container(
                        key: StoriesBarKeys.storyRing,
                        padding: const EdgeInsets.all(2.5),
                        decoration: storyRingDecoration(
                          colorScheme,
                          author.hasUnseen,
                        ),
                        child: Container(
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Theme.of(context).scaffoldBackgroundColor,
                          ),
                          child: BCAvatar(
                            radius: radius,
                            avatarUrl: author.avatarUrl,
                            name: author.label,
                            resolveMxc: BareChatBackend().resolveMxc,
                          ),
                        ),
                      )),
                    ),
                    const SizedBox(height: 4),
                    SizedBox(
                      width: width,
                      child: Text(
                        author.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AddStorySlot extends StatelessWidget {
  final double radius;
  final VoidCallback onTap;

  const _AddStorySlot({required this.radius, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final width = radius * 2 + 12;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/
      // touch only, invisible to keyboard focus traversal despite being
      // the only way to start a new story. Material + InkWell is focusable
      // and Enter/Space-activatable by default; the icon/label column is
      // excluded from semantics so its own inner Semantics(label: ...) and
      // the plain caption Text don't duplicate into this node's label.
      child: Semantics(
        identifier: StoriesBarIds.addStorySlot,
        button: true,
        label: (maybeL10n(context)?.storiesAddYourStory ?? 'Add your story'),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            child: ExcludeSemantics(
              child: SizedBox(
                width: width,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Semantics(
                      label: (maybeL10n(context)?.storiesAddYourStory ?? 'Add your story'),
                      child: Container(
                        key: StoriesBarKeys.addStorySlot,
                        width: radius * 2,
                        height: radius * 2,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: colorScheme.surfaceContainerHighest,
                          border: Border.all(color: colorScheme.outlineVariant),
                        ),
                        child: BCIcon(BCIcons.plus, color: colorScheme.primary),
                      ),
                    ),
                    const SizedBox(height: 4),
                    SizedBox(
                      width: width,
                      child: Text(
                        L10n.of(context).storiesBarYourStory,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
