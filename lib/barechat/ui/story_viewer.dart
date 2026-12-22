// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// START_STORY_VIEWER
/// purpose: Full-screen story viewer (Stories feature, REQ-CHAT-016) —
/// segmented per-item progress bar, tap/long-press/swipe navigation,
/// positioned overlay text with spoiler support, and a clean skip over
/// redacted items (fixes upstream FC #269: a redacted story used to stay
/// as an empty placeholder; here it's simply never shown at all). Media is
/// always laid out with an aspect-ratio-preserving fit (FC #275: "story
/// content is vertically stretched" — `BoxFit.contain` for images,
/// `AspectRatio` for video, exactly like [BCVideoPreview]/[BCImagePreview]
/// already do for regular timeline media).
///
/// Story rooms are always encrypted (see stories_bar.dart's contract doc),
/// so media always arrives as `content.file` — this reuses the exact same
/// decrypt-and-render machinery as regular messages
/// (EncryptedMediaCache/BCMediaImage for images, the same
/// decrypt-to-local-file-then-VideoPlayerController pattern as
/// [BCVideoPreview] for video) rather than reinventing attachment decrypt.
///
/// ── Backend-contract note ── same situation as stories_bar.dart:
/// `getStoryItems`/`markStorySeen` are being added to `BareChatBackend` by a
/// sibling worktree in parallel and don't exist in this one yet, so the
/// defaults below go through a `dynamic` cast rather than a static
/// reference (which wouldn't compile). Widget tests inject
/// [StoryViewerScreen.itemsLoader]/[onMarkSeen] instead.
import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show StoryViewerIds, StoryViewerKeys;
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/stories_bar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

/// One entry of `getStoryItems(roomId)`'s `items` array.
class StoryItem {
  final String eventId;
  final String sender;
  final int ts;
  final String mediaMsgtype; // 'm.image' | 'm.video'
  final Map<String, dynamic>? file;
  final Map<String, dynamic> info;
  final String? overlayText;
  final double? overlayDx;
  final double? overlayDy;
  final bool redacted;

  const StoryItem({
    required this.eventId,
    required this.sender,
    this.ts = 0,
    this.mediaMsgtype = 'm.image',
    this.file,
    this.info = const {},
    this.overlayText,
    this.overlayDx,
    this.overlayDy,
    this.redacted = false,
  });

  factory StoryItem.fromJson(Map<String, dynamic> json) {
    // Both-or-neither: a partially-valid position (only one axis present or
    // in range) falls back entirely to the default position rather than
    // mixing one real axis with one guessed one.
    var dx = (json['overlay_dx'] as num?)?.toDouble();
    var dy = (json['overlay_dy'] as num?)?.toDouble();
    if (dx == null || dy == null || dx < 0 || dx > 1 || dy < 0 || dy > 1) {
      dx = null;
      dy = null;
    }
    return StoryItem(
      eventId: json['event_id']?.toString() ?? '',
      sender: json['sender']?.toString() ?? '',
      ts: (json['ts'] as num?)?.toInt() ?? 0,
      mediaMsgtype: json['story_media_msgtype']?.toString() ?? 'm.image',
      file: json['file'] is Map
          ? Map<String, dynamic>.from(json['file'] as Map)
          : null,
      info: json['info'] is Map
          ? Map<String, dynamic>.from(json['info'] as Map)
          : const {},
      overlayText: json['overlay_text']?.toString(),
      overlayDx: dx,
      overlayDy: dy,
      redacted: json['redacted'] == true,
    );
  }

  bool get isVideo => mediaMsgtype == 'm.video';

  Duration? get infoDuration {
    final ms = info['duration'];
    if (ms is num && ms > 0) return Duration(milliseconds: ms.toInt());
    return null;
  }
}

typedef StoryItemsLoader = Future<List<dynamic>> Function(String roomId);
typedef StoryMarkSeen = Future<void> Function(String roomId, String eventId);
typedef StoryDelete = Future<void> Function(String roomId, String eventId);

class StoryViewerScreen extends StatefulWidget {
  final List<StoryAuthor> authors;
  final int initialIndex;

  /// Test/DI seam — defaults to the real backend call. See file doc comment.
  final StoryItemsLoader? itemsLoader;

  /// Test/DI seam — defaults to the real backend call. See file doc comment.
  final StoryMarkSeen? onMarkSeen;

  /// REQ-MISC-025 test/DI seam — defaults to the real `deleteStory` FFI
  /// call (`BareChatBackend().deleteStory`). Lets a widget test assert what
  /// happens on confirm/failure without a live homeserver.
  final StoryDelete? onDeleteStory;

  /// REQ-MISC-025 test/DI seam for "who am I" — defaults to
  /// `BareChatBackend().userId`. The delete action is gated on this
  /// matching a [StoryItem.sender], which is the event's own server-stamped
  /// sender field (see [StoryItem.fromJson]), never a client-displayed
  /// name, so authorship can't be spoofed by editing a display name.
  final String? currentUserId;

  /// Reply affordance hook — a sibling block (reply flow) wires the actual
  /// reply UI/logic to this; this screen only shows a tappable "Reply"
  /// pill when non-null and calls back out on tap.
  final VoidCallback? onReply;

  /// How long an image item stays on screen; also the video fallback when
  /// the real duration can't be determined. Overridable so tests don't
  /// have to wait out a real 5 seconds per item.
  final Duration imageDuration;

  const StoryViewerScreen({
    super.key,
    required this.authors,
    required this.initialIndex,
    this.itemsLoader,
    this.onMarkSeen,
    this.onDeleteStory,
    this.currentUserId,
    this.onReply,
    this.imageDuration = const Duration(seconds: 5),
  });

  @override
  State<StoryViewerScreen> createState() => _StoryViewerScreenState();
}

class _StoryViewerScreenState extends State<StoryViewerScreen>
    with TickerProviderStateMixin, ErrorHandler<StoryViewerScreen> {
  int _authorIndex = 0;
  int _itemIndex = 0;
  List<StoryItem> _items = const [];
  bool _loadingAuthor = true;
  bool _paused = false;

  AnimationController? _progress;
  VideoPlayerController? _video;
  bool _videoErrored = false;

  @override
  void initState() {
    super.initState();
    if (widget.authors.isEmpty) {
      _loadingAuthor = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
      return;
    }
    _authorIndex = widget.initialIndex.clamp(0, widget.authors.length - 1);
    _loadAuthor(_authorIndex, resetItems: true);
  }

  @override
  void dispose() {
    _disposeItemControllers();
    super.dispose();
  }

  // ── data loading ──────────────────────────────────────────────────

  Future<void> _loadAuthor(
    int authorIndex, {
    required bool resetItems,
    bool startAtEnd = false,
  }) async {
    if (authorIndex < 0) {
      // Already at the very first author's first item — nothing earlier to
      // show. Restart the current item instead of leaving the viewer stuck.
      if (_items.isNotEmpty) {
        setState(() => _itemIndex = 0);
        _startItem(_items[_itemIndex]);
      } else {
        _close();
      }
      return;
    }
    if (authorIndex >= widget.authors.length) {
      _close();
      return;
    }
    setState(() {
      _authorIndex = authorIndex;
      _loadingAuthor = true;
      if (resetItems) _items = const [];
    });
    final roomId = widget.authors[authorIndex].roomId;
    try {
      final raw = await (widget.itemsLoader ?? _defaultItemsLoader)(roomId);
      final items = raw
          .whereType<Map>()
          .map((m) => StoryItem.fromJson(Map<String, dynamic>.from(m)))
          .toList();
      EncryptedMediaCache.noteRoom(roomId, items.map((i) => i.eventId));
      if (!mounted) return;
      setState(() {
        _items = items;
        _itemIndex = startAtEnd ? items.length - 1 : 0;
        _loadingAuthor = false;
      });
      _enterItem(fromBack: startAtEnd);
    } catch (_) {
      if (!mounted) return;
      // Couldn't load this author at all — skip further in the same
      // direction rather than getting stuck on a spinner forever.
      if (startAtEnd) {
        _loadAuthor(authorIndex - 1, resetItems: true, startAtEnd: true);
      } else {
        _loadAuthor(authorIndex + 1, resetItems: true);
      }
    }
  }

  static Future<List<dynamic>> _defaultItemsLoader(String roomId) async {
    // ignore: avoid_dynamic_calls — see file doc comment.
    final backend = BareChatBackend() as dynamic;
    final Object? result = await backend.getStoryItems(roomId);
    return List<dynamic>.from(result as List);
  }

  static Future<void> _defaultMarkSeen(String roomId, String eventId) async {
    // ignore: avoid_dynamic_calls — see file doc comment.
    final backend = BareChatBackend() as dynamic;
    await backend.markStorySeen(roomId, eventId);
  }

  // REQ-MISC-025: deleteStory is a real (non-dynamic) BareChatBackend method
  // — unlike getStoryItems/markStorySeen above, it was never behind the
  // sibling-worktree contract gap this file's doc comment describes — so
  // this calls it directly rather than through a `dynamic` cast.
  static Future<void> _defaultDeleteStory(String roomId, String eventId) =>
      BareChatBackend().deleteStory(roomId, eventId);

  // ── item navigation ───────────────────────────────────────────────

  /// Lands on the first non-redacted item in the current direction from
  /// `_itemIndex`, cascading to the next/previous author if this author's
  /// items are exhausted (or all redacted).
  void _enterItem({required bool fromBack}) {
    if (_items.isEmpty) {
      if (fromBack) {
        _loadAuthor(_authorIndex - 1, resetItems: true, startAtEnd: true);
      } else {
        _loadAuthor(_authorIndex + 1, resetItems: true);
      }
      return;
    }
    while (_itemIndex >= 0 &&
        _itemIndex < _items.length &&
        _items[_itemIndex].redacted) {
      _itemIndex += fromBack ? -1 : 1;
    }
    if (_itemIndex >= _items.length) {
      _loadAuthor(_authorIndex + 1, resetItems: true);
      return;
    }
    if (_itemIndex < 0) {
      _loadAuthor(_authorIndex - 1, resetItems: true, startAtEnd: true);
      return;
    }
    _startItem(_items[_itemIndex]);
  }

  Future<void> _advance({required bool fromBack}) async {
    if (!fromBack && _itemIndex < _items.length) {
      final item = _items[_itemIndex];
      if (!item.redacted) {
        final markSeen = widget.onMarkSeen ?? _defaultMarkSeen;
        unawaited(
          // Best-effort read marker: the user has already seen this item
          // (they're actively viewing it right now) regardless of whether
          // the server accepts this write, and there is no local UI state
          // that depends on it succeeding — worst case is this story shows
          // as unseen again later, which is a minor, recoverable staleness,
          // not a lost action.
          markSeen(
            widget.authors[_authorIndex].roomId,
            item.eventId,
          ).catchError((_) {}),
        );
      }
    }
    setState(() => _itemIndex += fromBack ? -1 : 1);
    _enterItem(fromBack: fromBack);
  }

  void _close() {
    if (!mounted) return;
    Navigator.of(context).maybePop();
  }

  // ── delete (REQ-MISC-025) ────────────────────────────────────────────

  /// Gate for showing the delete action: the item's own server-stamped
  /// `sender` (never a client-editable display name — see [StoryItem]'s doc
  /// comment) must match the viewing user's own id.
  bool _isAuthor(StoryItem item) {
    var me = widget.currentUserId;
    if (me == null) {
      try {
        me = BareChatBackend().userId;
      } catch (_) {
        // BareChatBackend()'s `_auth` is a `late` field, only set by
        // `.init()`/`injectTestBackend` — reading `.userId` before either
        // has run throws LateInitializationError rather than returning
        // null. Every pre-existing widget test in this file pumps
        // StoryViewerScreen with no live backend and no `currentUserId`
        // override at all, so this has to fail closed (no identity to
        // prove authorship with → don't offer the delete action) instead
        // of crashing `build()`.
        me = null;
      }
    }
    return me != null && me == item.sender;
  }

  Future<void> _confirmAndDeleteStory(StoryItem item, String roomId) async {
    _pause();
    final l10n = L10n.of(context);
    final confirm = await confirmDialog(
      context,
      title: l10n.deleteStoryTitle,
      message: l10n.deleteStoryMessage,
      confirmLabel: l10n.delete,
      destructive: true,
    );
    if (!confirm) {
      if (mounted) _resume();
      return;
    }
    try {
      await (widget.onDeleteStory ?? _defaultDeleteStory)(roomId, item.eventId);
    } catch (e) {
      if (!mounted) return;
      showError(e, label: l10n.chatViewLabelDeleteFailed);
      _resume();
      return;
    }
    if (!mounted) return;
    _dropDeletedItem(item);
  }

  /// Marks [item] redacted in the local `_items` list (without waiting for
  /// a sync) and re-enters navigation from the same index — reusing the
  /// exact same "skip a redacted item" engine [_enterItem] already has for
  /// server-redacted stories, rather than duplicating that skip logic here.
  void _dropDeletedItem(StoryItem item) {
    final idx = _items.indexWhere((i) => i.eventId == item.eventId);
    if (idx == -1) return;
    setState(() {
      _items = [
        for (var i = 0; i < _items.length; i++)
          if (i == idx)
            StoryItem(
              eventId: item.eventId,
              sender: item.sender,
              ts: item.ts,
              redacted: true,
            )
          else
            _items[i],
      ];
    });
    // Unlike a redacted item found already-skipped on load (which never had
    // its own controller started), the just-deleted item's `_progress`/
    // `_video` are live and mid-playback right up to this call — stop them
    // now rather than leaving an un-disposed, still-forwarding
    // AnimationController behind when there's no next item to hand it off
    // to via `_startItem` (e.g. deleting the last item closes the viewer).
    _disposeItemControllers();
    _enterItem(fromBack: false);
  }

  // ── per-item playback (image timer / video controller) ─────────────

  // REQ-PLAT-038: the three `AnimationController`s created below/in
  // [_prepareVideo]/[_startFallbackTimer] deliberately do NOT check
  // `reduceMotionOf` — audited this pass and confirmed they're the
  // functional auto-advance timer for how long a story stays on screen,
  // not decorative motion: [_onProgressStatus] advances to the next item
  // when the controller *completes*, so collapsing its `duration` to zero
  // (or otherwise skipping the animation) would make every story flash by
  // instantly instead of merely removing a visual flourish — a behavior
  // change "reduce motion" isn't meant to make. The moving progress-bar
  // fill in [_progressSegments] is driven by this same controller for the
  // same reason (it's a real-time countdown indicator, not cosmetic).
  void _startItem(StoryItem item) {
    _disposeItemControllers();
    if (item.isVideo) {
      if (item.file == null) {
        _startFallbackTimer(item);
      } else {
        _prepareVideo(item);
      }
    } else {
      _progress =
          AnimationController(vsync: this, duration: widget.imageDuration)
            ..addStatusListener(_onProgressStatus)
            ..forward();
    }
    setState(() {});
  }

  Future<void> _prepareVideo(StoryItem item) async {
    final file = item.file!;
    final path = await EncryptedMediaCache.resolve(item.eventId, file);
    if (!_stillOnItem(item)) return;
    if (path == null) {
      _startFallbackTimer(item);
      return;
    }
    final controller = VideoPlayerController.file(File(path));
    try {
      await controller.initialize();
    } catch (_) {
      controller.dispose();
      if (_stillOnItem(item)) _startFallbackTimer(item);
      return;
    }
    if (!_stillOnItem(item)) {
      controller.dispose();
      return;
    }
    final duration = controller.value.duration.inMilliseconds > 0
        ? controller.value.duration
        : (item.infoDuration ?? widget.imageDuration);
    _video = controller;
    _progress = AnimationController(vsync: this, duration: duration)
      ..addStatusListener(_onProgressStatus)
      ..forward();
    controller.play();
    setState(() {});
  }

  void _startFallbackTimer(StoryItem item) {
    setState(() => _videoErrored = true);
    _progress =
        AnimationController(
            vsync: this,
            duration: item.infoDuration ?? widget.imageDuration,
          )
          ..addStatusListener(_onProgressStatus)
          ..forward();
  }

  bool _stillOnItem(StoryItem item) =>
      mounted &&
      _items.isNotEmpty &&
      _itemIndex < _items.length &&
      _items[_itemIndex].eventId == item.eventId;

  void _onProgressStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) _advance(fromBack: false);
  }

  void _disposeItemControllers() {
    _progress?.removeStatusListener(_onProgressStatus);
    _progress?.dispose();
    _progress = null;
    _video?.dispose();
    _video = null;
    _videoErrored = false;
  }

  void _pause() {
    if (_loadingAuthor || _items.isEmpty) return;
    _progress?.stop();
    _video?.pause();
    setState(() => _paused = true);
  }

  void _resume() {
    if (!_paused) return;
    _progress?.forward();
    _video?.play();
    setState(() => _paused = false);
  }

  // ── build ──────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // _itemIndex can briefly point past the end of _items right after
    // _close() calls maybePop() on the very last item of the very last
    // author: the pop is animated, so this State stays mounted (and gets
    // rebuilt) for the duration of that transition, before _loadAuthor's
    // out-of-range branch ever gets a chance to reset _items/_itemIndex.
    // Falling back to the spinner rather than indexing in is what keeps
    // that transition from crashing instead of just fading to black.
    final canShowItem =
        !_loadingAuthor && _itemIndex >= 0 && _itemIndex < _items.length;
    return Scaffold(
      // Fixed on purpose: full-screen media viewer, black backdrop and white controls in every theme.
      backgroundColor: const Color(0xFF000000),
      body: SafeArea(
        child: canShowItem
            ? _buildViewer(context)
            : const Center(
                child: CircularProgressIndicator(color: Color(0xFFFFFFFF)),
              ),
      ),
    );
  }

  Widget _buildViewer(BuildContext context) {
    final item = _items[_itemIndex];
    final author = widget.authors[_authorIndex];
    // REQ-THEME-019: deliberately NOT converted this pass — a single
    // GestureDetector fusing three genuinely pointer-only gestures that
    // Material/InkWell has no equivalent for: `onTapUp` reads the tap's
    // *position* to decide advance-vs-rewind (left third vs. the rest of
    // the screen), `onLongPressStart`/`onLongPressEnd` pause/resume for as
    // long as the pointer is held down (InkWell's Enter/Space activation
    // only ever fires `onTap`, and has no "held down" state to drive a
    // pause), and `onVerticalDragEnd` closes on a downward fling. None of
    // these map onto a single discrete "activate" target, so wrapping this
    // in InkWell would either lose the position-dependent advance/rewind
    // split, the press-and-hold pause, or the swipe-to-close, not just
    // change how it's reached. The header's own "Close" IconButton a few
    // dozen lines below (see the `Row` inside the `story-header` Column)
    // already gives keyboard/switch-access users a real, Tab-reachable,
    // Enter/Space-activatable equivalent for the swipe-to-close half of
    // this gesture; advance/rewind and pause/resume currently have no
    // keyboard equivalent at all, which is a real, remaining gap this pass
    // does not attempt to close (it would need actual new UI — e.g.
    // dedicated next/previous buttons — not just a GestureDetector-to-
    // InkWell swap). See REQ-THEME-019.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (details) {
        if (_paused) return;
        final width = MediaQuery.sizeOf(context).width;
        _advance(fromBack: details.globalPosition.dx < width * 0.3);
      },
      onLongPressStart: (_) => _pause(),
      onLongPressEnd: (_) => _resume(),
      onVerticalDragEnd: (details) {
        if ((details.primaryVelocity ?? 0) > 200) _close();
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            key: StoryViewerKeys.storyMedia(item.eventId),
            child: Semantics(
              identifier: StoryViewerIds.storyMedia,
              container: true,
              child: _buildMedia(item),
            ),
          ),
          // REQ-MISC-004 (FC #258, "text position in stories"): the
          // composer lets the author drag the overlay text anywhere in the
          // full 0.0-1.0 box, including right on top of this header's
          // progress bar/avatar/close button or the reply affordance below.
          // Confining the Align to a Positioned band that stops short of
          // both — rather than the full-screen Stack — means the *stored*
          // dx/dy fraction can never place the text over another element,
          // regardless of what an author (or an old/out-of-range story
          // posted before this fix) recorded.
          Positioned(
            top: _overlayTextTopInset,
            bottom: widget.onReply != null
                ? _overlayTextBottomInsetWithReply
                : _overlayTextBottomInset,
            left: 0,
            right: 0,
            child: Align(
              alignment: _overlayAlignment(item),
              child: _buildOverlayText(item),
            ),
          ),
          Positioned(
            top: 8,
            left: 8,
            right: 8,
            child: Semantics(
              identifier: StoryViewerIds.storyHeader,
              container: true,
              explicitChildNodes: true,
              child: Column(
              key: StoryViewerKeys.storyHeader,
              children: [
                Semantics(
                  identifier: StoryViewerIds.storyProgressBar,
                  container: true,
                  child: AnimatedBuilder(
                    animation: _progress ?? kAlwaysDismissedAnimation,
                    builder: (context, _) => Row(
                      key: StoryViewerKeys.storyProgressBar,
                      children: _progressSegments(),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    BCAvatar(
                      radius: 14,
                      avatarUrl: author.avatarUrl,
                      name: author.label,
                      resolveMxc: BareChatBackend().resolveMxc,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        author.label,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFFFFFFF),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (_isAuthor(item))
                      withSemanticsIdAndTooltip(StoryViewerIds.storyDeleteButton, L10n.of(context).deleteStoryTooltip, IconButton(
                        key: StoryViewerKeys.storyDeleteButton,
                        tooltip: L10n.of(context).deleteStoryTooltip,
                        icon: const Icon(
                          Icons.delete_outline,
                          color: Color(0xFFFFFFFF),
                        ),
                        onPressed: () =>
                            _confirmAndDeleteStory(item, author.roomId),
                      )),
                    IconButton(
                      tooltip: L10n.of(context).close,
                      icon: const Icon(Icons.close, color: Color(0xFFFFFFFF)),
                      onPressed: _close,
                    ),
                  ],
                ),
              ],
            ),
            ),
          ),
          if (widget.onReply != null)
            Positioned(
              left: 16,
              right: 16,
              bottom: 24,
              child: Center(child: _buildReplyAffordance()),
            ),
        ],
      ),
    );
  }

  List<Widget> _progressSegments() {
    return List.generate(_items.length, (i) {
      final value = i < _itemIndex
          ? 1.0
          : (i == _itemIndex ? (_progress?.value ?? 0).clamp(0.0, 1.0) : 0.0);
      return Expanded(
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 2),
          height: 3,
          alignment: Alignment.centerLeft,
          decoration: BoxDecoration(
            color: const Color(0x4DFFFFFF),
            borderRadius: BorderRadius.circular(2),
          ),
          child: FractionallySizedBox(
            widthFactor: value,
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFFFFFFFF),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      );
    });
  }

  Widget _buildMedia(StoryItem item) {
    final file = item.file;
    if (file == null) {
      return const Center(
        child: Icon(Icons.broken_image, color: Color(0x62FFFFFF), size: 48),
      );
    }
    if (item.isVideo) return _buildVideo();
    return BCMediaImage(
      file: file,
      jobId: item.eventId,
      fit: BoxFit.contain,
      width: double.infinity,
      height: double.infinity,
      errorBuilder: (context, error, stack) => const Center(
        child: Icon(Icons.broken_image, color: Color(0x62FFFFFF), size: 48),
      ),
    );
  }

  Widget _buildVideo() {
    if (_videoErrored) {
      return const Center(
        child: Icon(Icons.broken_image, color: Color(0x62FFFFFF), size: 48),
      );
    }
    final controller = _video;
    if (controller == null || !controller.value.isInitialized) {
      return const Center(
        child: CircularProgressIndicator(color: Color(0xFFFFFFFF)),
      );
    }
    // Mirrors BCVideoPreview: Center + AspectRatio never stretches, crops,
    // or squeezes the video (FC #1962/#275).
    return Center(
      child: AspectRatio(
        aspectRatio: controller.value.aspectRatio,
        child: VideoPlayer(controller),
      ),
    );
  }

  // Header band: Positioned(top: 8) + progress bar (3) + spacer (8) +
  // avatar/name/close row (~48, dominated by IconButton's default 48x48 tap
  // target) = ~67, plus a small buffer.
  static const double _overlayTextTopInset = 76;
  // Reply-affordance band: Positioned(bottom: 24) + the pill button's own
  // height (~40, padding + icon/text row) = ~64, plus a small buffer.
  static const double _overlayTextBottomInsetWithReply = 76;
  // No reply affordance on this screen: just keep the text off the very
  // edge of the display.
  static const double _overlayTextBottomInset = 16;

  /// (0,0)-(1,1) normalized anchor → Alignment's (-1,-1)-(1,1) space.
  /// Both-or-neither: [StoryItem.fromJson] already nulls out a partially
  /// invalid position, so here it's just "have both" vs. "use the default".
  Alignment _overlayAlignment(StoryItem item) {
    final dx = item.overlayDx;
    final dy = item.overlayDy;
    if (dx == null || dy == null)
      return const Alignment(0, 0.75); // bottom-center default
    return Alignment(dx * 2 - 1, dy * 2 - 1);
  }

  Widget _buildOverlayText(StoryItem item) {
    final text = item.overlayText;
    if (text == null || text.isEmpty) return const SizedBox.shrink();
    return withSemanticsId(StoryViewerIds.storyOverlayText, Container(
      key: StoryViewerKeys.storyOverlayText,
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * 0.8,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0x73000000),
        borderRadius: BorderRadius.circular(8),
      ),
      // Exactly how message_bubble.dart renders ||spoiler|| text — no
      // reimplementation of the tap-to-reveal styling here.
      // Text.rich, not RichText: the caption follows the system text size.
      child: Text.rich(
        TextSpan(
          children: parseSpoilers(
            text,
            const TextStyle(color: Color(0xFFFFFFFF), fontSize: 16),
          ),
        ),
        textAlign: TextAlign.center,
      ),
    ));
  }

  Widget _buildReplyAffordance() {
    // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/touch
    // only, invisible to keyboard focus traversal despite being the only
    // way to open the reply composer from the story viewer. Material +
    // InkWell is focusable and Enter/Space-activatable by default; the
    // visible pill (icon + "Reply to story" label) is excluded from
    // semantics so its own Text doesn't duplicate into this node's label.
    //
    // REQ-THEME-019 (focus visibility, WCAG 2.1 SC 2.4.7): explicit
    // `focusColor` added below — without it, `InkWell` falls back to
    // `Theme.of(context).focusColor`, which in this app's *light* theme is
    // `Color(0x1F000000)` (black 12%, see theme_data.dart's default).
    // This screen's Scaffold is unconditionally `Color(0xFF000000)` regardless
    // of the app's light/dark theme setting (a fullscreen media viewer, by
    // design, same as image_preview.dart/video_preview.dart) — and
    // painting a black-alpha tint on top of a literally-black background
    // is mathematically identical to painting nothing at all, so a
    // keyboard-only sighted user in light theme saw zero visible change on
    // focus. Confirmed empirically (before this fix) by
    // test/barechat/focus_visibility_test.dart capturing zero differing
    // pixels within this pill's own bounds. Fixed with the same
    // `Color(0x3DFFFFFF)` tint this exact pill already uses for its own
    // resting-state background a few lines below — reusing this file's
    // own established "visible against an always-black surface" color,
    // not inventing a new one — which is visible regardless of theme
    // brightness since it never depends on `Theme.of(context)` at all.
    final replyToStory = L10n.of(context).replyToStory;
    // The semantics wrapper merges everything below it into one node, so it
    // goes outermost: the label, the button role and the tap action stay one
    // node (a wrapper placed below the label's Semantics would split them).
    return withSemanticsId(StoryViewerIds.storyReplyAffordance, Semantics(
      button: true,
      label: replyToStory,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: StoryViewerKeys.storyReplyAffordance,
          borderRadius: BorderRadius.circular(24),
          focusColor: const Color(0x3DFFFFFF),
          onTap: widget.onReply,
          child: ExcludeSemantics(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0x3DFFFFFF),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: const Color(0x8AFFFFFF)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.reply, color: Color(0xFFFFFFFF), size: 18),
                  const SizedBox(width: 8),
                  Text(
                    replyToStory,
                    style: const TextStyle(color: Color(0xFFFFFFFF)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ));
  }
}

// END_STORY_VIEWER
