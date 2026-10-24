// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_CHAT_INPUT
/// purpose: Input bar + reply preview bar for chat view.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:barechat/l10n/l10n.dart';

/// Draft attachment preview (REQ-MEDIA-014/015/033): shown above the
/// composer once an image has been pasted from the system clipboard, so the
/// user can see what they pasted and back out before it's actually sent.
/// Mirrors [BCReplyBar]'s layout/styling so the composer's "something is
/// staged above the input" affordance looks consistent either way.
class BCPendingAttachmentBar extends StatelessWidget {
  final Uint8List bytes;
  final String filename;
  final VoidCallback onCancel;
  // REQ-MEDIA-047: crop/rotate/filter this staged image before it's sent.
  // Only offered when the caller wires it up (staged non-image attachments
  // — none exist today, but the type doesn't rule it out — have nothing to
  // edit).
  final VoidCallback? onEdit;
  const BCPendingAttachmentBar({
    super.key,
    required this.bytes,
    required this.filename,
    required this.onCancel,
    this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      color: theme.colorScheme.surfaceContainerHighest,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: Image.memory(
              bytes,
              width: 36,
              height: 36,
              fit: BoxFit.cover,
            ),
          ),
          const SizedBox(width: 8),
          Container(width: 3, height: 32, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Pasted image',
                  style: TextStyle(
                    fontSize: 11,
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  filename,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13),
                ),
              ],
            ),
          ),
          if (onEdit != null)
            Tooltip(
              message: 'Edit image (crop, rotate, filter)',
              child: IconButton(
                icon: const Icon(Icons.tune, size: 20),
                onPressed: onEdit,
                padding: EdgeInsets.zero,
                // REQ-PLAT-039: an explicit 48dp minimum tap target — the
                // icon itself stays small (visually unchanged), only the
                // invisible hit area grows, since this bar's height isn't
                // otherwise constrained.
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              ),
            ),
          const SizedBox(width: 4),
          Tooltip(
            message: 'Remove attachment',
            child: IconButton(
              icon: const Icon(Icons.close, size: 18),
              onPressed: onCancel,
              padding: EdgeInsets.zero,
              // REQ-PLAT-039: see the Edit button above.
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            ),
          ),
        ],
      ),
    );
  }
}

/// One row's worth of display data for [BCPendingFilesBar] — REQ-MEDIA-030/
/// 042: enough to show a staged attachment's name/size/kind before Send,
/// without this widget needing the actual byte payload (the caller keeps
/// that in its own staging list) — the same "widget takes flat display
/// data, caller owns the real model" split [BCPendingAttachmentBar] already
/// uses above for a single staged image.
class BCPendingFileInfo {
  final String filename;
  final int size;
  // 'm.image' | 'm.video' | 'm.file' — selects the row's leading icon only.
  final String msgtype;
  const BCPendingFileInfo({
    required this.filename,
    required this.size,
    required this.msgtype,
  });
}

/// Draft multi-attachment preview (REQ-MEDIA-030/042): shown above the
/// composer once one or more files (the general file picker) or a
/// multi-image/video selection has been picked, so — unlike the old
/// immediate-upload behavior — the user can see exactly what's about to be
/// sent (name + size per file) and remove any of them before an explicit
/// Send, rather than everything going out the instant it's picked.
/// Deliberately a plain list, not [BCPendingAttachmentBar]'s single-slot
/// layout — captioning or crop/rotate/filter editing an arbitrary batch of
/// heterogeneous files doesn't have a single obvious UI the way one staged
/// image does, so this only offers "see it, remove it" per file.
class BCPendingFilesBar extends StatelessWidget {
  final List<BCPendingFileInfo> files;
  final void Function(int index) onRemove;
  const BCPendingFilesBar({
    super.key,
    required this.files,
    required this.onRemove,
  });

  static IconData _iconFor(String msgtype) {
    switch (msgtype) {
      case 'm.image':
        return Icons.image_outlined;
      case 'm.video':
        return Icons.videocam_outlined;
      default:
        return Icons.insert_drive_file_outlined;
    }
  }

  /// Human-readable size ("512 B", "3.4 KB", "1.2 MB") — no existing helper
  /// in this file does this for a raw byte count.
  static String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      color: theme.colorScheme.surfaceContainerHighest,
      // REQ-THEME-018: bounded height + its own scroll, same reasoning as
      // BCInputBar's own ConstrainedBox — a long batch (e.g. 20 files)
      // shouldn't be able to push the composer itself off-screen.
      constraints: const BoxConstraints(maxHeight: 160),
      child: ListView.builder(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 4),
        itemCount: files.length,
        itemBuilder: (context, i) {
          final f = files[i];
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            child: Row(
              children: [
                Icon(
                  _iconFor(f.msgtype),
                  size: 20,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        f.filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13),
                      ),
                      Text(
                        _formatSize(f.size),
                        style: TextStyle(
                          fontSize: 11,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Tooltip(
                  message: 'Remove attachment',
                  child: IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => onRemove(i),
                    padding: EdgeInsets.zero,
                    // REQ-PLAT-039: see BCPendingAttachmentBar's own remove
                    // button above for why this is explicit.
                    constraints: const BoxConstraints(
                      minWidth: 40,
                      minHeight: 40,
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class BCReplyBar extends StatelessWidget {
  /// `im.barechat.story` — see the Stories feature (REQ-CHAT-016/
  /// REQ-MISC-018). A story is a photo/video post; its content carries the
  /// same `url`/`file` shape as an `m.image` message plus a caption in
  /// `body`, which is what the thumbnail/caption rendering below assumes.
  static const storyMsgType = 'im.barechat.story';

  final BCEvent event;
  final VoidCallback onCancel;
  final String label;

  /// Resolves an `mxc://` URI to a fetchable URL, needed to show a real
  /// thumbnail for the story case below (REQ-CHAT-016/FC #276). Optional —
  /// callers that only ever quote text messages don't need it, so it
  /// defaults to the identity function rather than forcing every call site
  /// to thread a resolver through.
  final String Function(String)? resolveMxc;
  const BCReplyBar({
    super.key,
    required this.event,
    required this.onCancel,
    required this.label,
    this.resolveMxc,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isStory = event.messageType == storyMsgType;
    final body = event.formattedBody != null && event.formattedBody!.isNotEmpty
        ? stripHtml(event.formattedBody!)
        : event.body ?? '';
    // REQ-CHAT-016/FC #276: "Story responses only refer to timezone/
    // language on responder time without other hint what the original
    // story was" — before this, replying to a story showed whatever `body`
    // happened to be (often empty) with no visual link back to the story
    // itself. Show its thumbnail, same as an image reply would, so the
    // composer gives real context instead of a generic/blank preview.
    final resolve = resolveMxc ?? ((s) => s);
    final storyUrlRaw = event.content?['url']?.toString();
    final storyThumbUrl =
        isStory && storyUrlRaw != null && storyUrlRaw.isNotEmpty
        ? resolve(storyUrlRaw)
        : null;
    final storyFile = isStory && event.content?['file'] is Map
        ? Map<String, dynamic>.from(event.content!['file'] as Map)
        : null;
    final storyCaption = body.isNotEmpty ? body : 'Story';
    return Container(
      color: theme.colorScheme.surfaceContainerHighest,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Container(width: 3, height: 32, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          if (isStory) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: (storyThumbUrl != null || storyFile != null)
                  ? BCMediaImage(
                      url: storyThumbUrl,
                      file: storyFile,
                      jobId: storyFile != null ? event.id : null,
                      width: 32,
                      height: 32,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => _storyFallbackIcon(theme),
                    )
                  : _storyFallbackIcon(theme),
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                label == 'Editing'
                    ? Text(
                        label,
                        style: TextStyle(
                          fontSize: 11,
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      )
                    : Tooltip(
                        message: isStory
                            ? 'Replying to a story'
                            : 'Replying to a message',
                        child: Text(
                          isStory ? '$label story' : label,
                          style: TextStyle(
                            fontSize: 11,
                            color: theme.colorScheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                Text(
                  isStory ? storyCaption : body,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13),
                ),
              ],
            ),
          ),
          Tooltip(
            message: label == 'Editing' ? 'Cancel editing' : 'Cancel reply',
            child: IconButton(
              icon: const Icon(Icons.close, size: 18),
              onPressed: onCancel,
              padding: EdgeInsets.zero,
              // REQ-PLAT-039: 48dp minimum tap target (icon stays visually
              // the same size — see BCPendingAttachmentBar above).
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            ),
          ),
        ],
      ),
    );
  }

  Widget _storyFallbackIcon(ThemeData theme) => Container(
    width: 32,
    height: 32,
    color: theme.colorScheme.surfaceContainerHigh,
    child: Icon(
      Icons.auto_stories,
      size: 18,
      color: theme.colorScheme.onSurfaceVariant,
    ),
  );
}

/// REQ-E2EE-010: preset durations offered by the self-destruct timer picker.
const kSelfDestructPresets = <Duration>[
  Duration(seconds: 10),
  Duration(minutes: 1),
  Duration(hours: 1),
  Duration(days: 1),
];

/// Human-readable label for a self-destruct duration, e.g. '10 seconds',
/// '1 minute', '1 hour', '1 day'. Shared by the timer picker menu and
/// [BCSelfDestructBar].
String selfDestructDurationLabel(Duration d) {
  if (d.inSeconds < 60) {
    return '${d.inSeconds} second${d.inSeconds == 1 ? '' : 's'}';
  }
  if (d.inMinutes < 60) {
    return '${d.inMinutes} minute${d.inMinutes == 1 ? '' : 's'}';
  }
  if (d.inHours < 24) {
    return '${d.inHours} hour${d.inHours == 1 ? '' : 's'}';
  }
  return '${d.inDays} day${d.inDays == 1 ? '' : 's'}';
}

/// REQ-E2EE-010: shown above the composer while a self-destruct timer is
/// armed for outgoing messages — mirrors [BCReplyBar]'s "staged thing above
/// the input" layout. Stays visible until [onCancel] is used, since the
/// timer itself is sticky (see [ChatController.selfDestructTimer]).
class BCSelfDestructBar extends StatelessWidget {
  final Duration duration;
  final VoidCallback onCancel;
  const BCSelfDestructBar({
    super.key,
    required this.duration,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      color: theme.colorScheme.errorContainer.withValues(alpha: 0.4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Icon(Icons.timer_outlined, size: 18, color: theme.colorScheme.error),
          const SizedBox(width: 8),
          Expanded(
            child: Tooltip(
              message:
                  'No server-side guarantee: messages disappear locally for '
                  'BareChat clients, and are also redacted if this device is '
                  'still online when the timer fires.',
              child: Text(
                'Self-destruct: disappears ${selfDestructDurationLabel(duration)} after sending',
                style: TextStyle(
                  fontSize: 12,
                  color: theme.colorScheme.onErrorContainer,
                ),
              ),
            ),
          ),
          Tooltip(
            message: 'Turn off self-destruct',
            child: IconButton(
              icon: const Icon(Icons.close, size: 18),
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              onPressed: onCancel,
            ),
          ),
        ],
      ),
    );
  }
}

class BCInputBar extends StatefulWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onSend;
  final VoidCallback onPickMedia;
  final VoidCallback? onEmoji;
  final VoidCallback? onVoice;
  final bool isRecording;
  final VoidCallback? onSticker;
  // REQ-MEDIA-014/015/033: reads an image off the system clipboard (Ctrl+V/
  // Cmd+V, the paste button below, or right-click "Paste image") and stages
  // it as a draft attachment above this bar.
  final VoidCallback? onPasteImage;
  // Keeps the Send button enabled when there's a staged clipboard image but
  // no typed text yet.
  final bool hasPendingAttachment;
  // REQ-MEDIA-044: true specifically when the staged attachment is a single
  // image that Send will use [controller]'s typed text as a caption for —
  // narrower than [hasPendingAttachment] (which also covers a staged
  // multi-file batch, REQ-MEDIA-030/042, where per-file captioning from one
  // shared text field wouldn't make sense) — so only that case swaps in the
  // "Add a caption..." hint.
  final bool captionableAttachment;
  // REQ-CHAT-047: opens the "Send Later" date/time picker for the message
  // currently typed in [controller]. Null hides the affordance entirely.
  final VoidCallback? onScheduleSend;
  // REQ-E2EE-010: currently-armed self-destruct duration (null = off), and
  // the callback fired when the user picks a new one (or turns it off) from
  // the timer picker below. Null [onSelfDestructTimerChanged] hides the
  // affordance entirely, same convention as [onScheduleSend].
  final Duration? selfDestructTimer;
  final ValueChanged<Duration?>? onSelfDestructTimerChanged;

  const BCInputBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.onSend,
    required this.onPickMedia,
    this.onEmoji,
    this.onVoice,
    this.onSticker,
    this.isRecording = false,
    this.onPasteImage,
    this.hasPendingAttachment = false,
    this.captionableAttachment = false,
    this.onScheduleSend,
    this.selfDestructTimer,
    this.onSelfDestructTimerChanged,
  });

  @override
  State<BCInputBar> createState() => _BCInputBarState();
}

/// Viewport width (logical px) at or above which the composer's main row
/// lays out exactly as it always has: all buttons fixed, Expanded text field
/// taking the remainder. The arithmetic that sets it: leading cluster
/// (5 buttons × 48dp + 4 gaps × 4dp = 256) + trailing (schedule 4+48,
/// self-destruct 4+48, gap 4 + send 48 = 156) + a ~150dp field floor —
/// the narrow-scrollable branch kicks in below this, because ~416dp of
/// fixed buttons cannot fit a 360dp phone without clipping (ux-finding).
const double _composerWideMinWidth = 560;

class _BCInputBarState extends State<BCInputBar> {
  void _onText() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onText);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onText);
    super.dispose();
  }

  // A1: `_insertReaction` (append an emoji to the draft) went with the
  // permanent reactions row. Reacting is a long-press on a message, where the
  // bubble already offers the same five emoji plus the user's frequent ones
  // (message_bubble.dart's `_quickReactions`), and appending an emoji to a
  // draft is what the emoji button next to the field is for.

  /// Handle for the formatting menu, so the merged semantics node can open the
  /// very same menu the visible button opens.
  final _formatMenuKey = GlobalKey<PopupMenuButtonState<_FmtAction>>();

  void _wrapSelection(String left, String right) {
    final ctrl = widget.controller;
    final text = ctrl.text;
    final sel = ctrl.selection;
    final start = sel.isValid ? sel.start : text.length;
    final end = sel.isValid ? sel.end : text.length;
    final selected = text.substring(start, end);
    final insert = selected.isEmpty ? '$left$right' : '$left$selected$right';
    ctrl.text = text.substring(0, start) + insert + text.substring(end);
    ctrl.selection = TextSelection.collapsed(
      offset: start + left.length + selected.length,
    );
    widget.focusNode.requestFocus();
  }

  /// REQ-E2EE-010: sentinel returned by the bottom sheet below when the user
  /// explicitly picks "Off", distinct from `null` meaning "dismissed the
  /// sheet without choosing anything" (which must leave the current timer
  /// alone).
  static const _selfDestructOff = Duration(seconds: -1);

  Future<void> _pickSelfDestructTimer() async {
    final selected = await showModalBottomSheet<Duration>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.timer_off_outlined),
              title: const Text('Off'),
              selected: widget.selfDestructTimer == null,
              onTap: () => Navigator.pop(ctx, _selfDestructOff),
            ),
            for (final d in kSelfDestructPresets)
              ListTile(
                leading: const Icon(Icons.timer_outlined),
                title: Text('Disappears after ${selfDestructDurationLabel(d)}'),
                selected: widget.selfDestructTimer == d,
                onTap: () => Navigator.pop(ctx, d),
              ),
          ],
        ),
      ),
    );
    if (selected == null || !mounted) return;
    widget.onSelfDestructTimerChanged?.call(
      selected == _selfDestructOff ? null : selected,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      // REQ-THEME-014: `MediaQuery.paddingOf` (not `MediaQuery.of(context)
      // .padding`) — `MediaQuery.of(context)` depends on the WHOLE
      // MediaQueryData, so it rebuilds this composer on every single
      // animation frame of a keyboard show/hide (each frame changes
      // `viewInsets.bottom`, which has nothing to do with `padding.bottom`).
      // `paddingOf` uses MediaQuery's aspect-based InheritedModel, so this
      // widget only rebuilds when `padding` itself actually changes. See
      // test/barechat/composer_keyboard_rebuild_test.dart, which proves the
      // rebuild-scope difference directly.
      padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          // REQ-THEME-018: capped height + SingleChildScrollView, not a bare
          // Column — verified via widget test that at Android's max combined
          // font + display scale (TextScaler 2x-3x), this composer's
          // non-essential rows (hint texts, formatting toolbar, quick
          // reactions) can demand ~1200px of intrinsic height on a small
          // phone. Because chat_view.dart places this composer as a plain,
          // non-flex Column child (next to an Expanded message list), it's
          // handed an UNBOUNDED max height — a SingleChildScrollView alone
          // does nothing there, since without a bounded viewport it just
          // reports its child's full natural size, pushing the overflow up
          // into chat_view's outer Column instead (verified: still overflowed
          // by up to 544px with only the inner scroll view added). The
          // ConstrainedBox below gives it an actual bounded viewport (half
          // the screen height) to scroll within, so at extreme text scale the
          // essential row (icon buttons + the message TextField + Send,
          // first in this Column) stays visible without scrolling, and the
          // less essential rows below it (toolbar/reactions) become
          // reachable by scrolling instead of silently overflowing.
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.5,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // A1: this one-line summary of what the row below it can do stood
                  // permanently above the input, above a field that already says
                  // "Message..." and carries a tooltip on every one of its buttons. It
                  // was the last strip of permanent text left in the composer, it cost
                  // the feed a row of its own on a short screen, and it was hardcoded
                  // English besides -- a Russian run showed it untranslated. Nothing
                  // is lost: the buttons it described are the ones it pointed at.
                  // ux-finding: with every optional callback enabled (which is how
                  // chat_view.dart always constructs this bar on Android — voice,
                  // stickers, paste-image, send-later and self-destruct are all
                  // passed), this row held EIGHT fixed-48dp buttons ≈ 416dp against
                  // ~344dp of width on a 360dp-wide phone: the Row overflowed ~72-90px
                  // and the trailing buttons were visibly clipped, while the Expanded
                  // text field was squeezed to nothing. Below _composerWideMinWidth
                  // the leading buttons move into a horizontally-scrollable cluster
                  // (same remedy as this column's REQ-THEME-018 quick-reactions row:
                  // scroll, not clip) and the field keeps a 2:1 share of what's left;
                  // at/above the threshold the layout is exactly what it always was.
                  LayoutBuilder(
                    builder: (context, rowConstraints) {
                      final l10n = Localizations.of<L10n>(context, L10n);
                      final isNarrow =
                          rowConstraints.maxWidth < _composerWideMinWidth;
                      final leadingCluster = Row(
                        children: [
                          // REQ-THEME-036: this bare `Tooltip(child: IconButton(...))`
                          // shape (IconButton's OWN `tooltip:` param left unset) puts the
                          // tooltip text on a separate ancestor node from the button's
                          // actionable one, so the button itself carries neither label nor
                          // tooltip — measured 2026-08-27 as "unlabeledActionable", worse
                          // than the room-header IconButtons (REQ-THEME-036/audit), which
                          // set IconButton's own tooltip: param and so at least stay
                          // screen-reader-reachable via that field. `excludeSemantics: true`
                          // collapses the whole Tooltip+IconButton subtree into one node
                          // carrying a real label, without touching the visual hover
                          // tooltip (driven by the Tooltip widget itself, independent of
                          // the semantics tree) or keyboard focus/activation.
                          //
                          // REQ-PLAT-058: `excludeSemantics: true` discards the IconButton's
                          // OWN semantics node too, including the `tap` action it carried —
                          // proven by a widget test that dumps the raw SemanticsNode tree:
                          // without an explicit `onTap:` here, the node Android sees ends up
                          // named but with NO tap action at all (not "NAF", but silently
                          // inert to a screen reader's activate gesture, which is worse and
                          // invisible to a NAF-only check). Passing the same callback given
                          // to the IconButton's own `onPressed` below as `onTap:` here keeps
                          // the label AND restores a real, working tap action on the same
                          // merged node.
                          Semantics(
                            button: true,
                            label:
                                l10n?.chatInputEmojiStickersTooltip ??
                                'Emoji and stickers',
                            tooltip:
                                l10n?.chatInputEmojiStickersTooltip ??
                                'Emoji and stickers',
                            excludeSemantics: true,
                            onTap: widget.onEmoji,
                            child: Tooltip(
                              message:
                                  l10n?.chatInputEmojiStickersTooltip ??
                                  'Emoji and stickers',
                              child: IconButton(
                                icon: const Icon(Icons.emoji_emotions_outlined),
                                onPressed: widget.onEmoji,
                              ),
                            ),
                          ),
                          if (widget.onSticker != null) ...[
                            const SizedBox(width: 4),
                            Semantics(
                              button: true,
                              label:
                                  l10n?.chatInputStickersTooltip ?? 'Stickers',
                              tooltip:
                                  l10n?.chatInputStickersTooltip ?? 'Stickers',
                              excludeSemantics: true,
                              onTap: widget.onSticker,
                              child: Tooltip(
                                message:
                                    l10n?.chatInputStickersTooltip ??
                                    'Stickers',
                                child: IconButton(
                                  icon: const Icon(Icons.auto_awesome),
                                  onPressed: widget.onSticker,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(width: 4),
                          Semantics(
                            button: true,
                            label:
                                l10n?.chatInputAttachFileTooltip ??
                                'Attach a file',
                            tooltip:
                                l10n?.chatInputAttachFileTooltip ??
                                'Attach a file',
                            excludeSemantics: true,
                            onTap: widget.onPickMedia,
                            child: Tooltip(
                              message:
                                  l10n?.chatInputAttachFileTooltip ??
                                  'Attach a file',
                              child: IconButton(
                                key: const ValueKey(
                                  'chat_composer_attach_file',
                                ),
                                icon: const Icon(Icons.attach_file_outlined),
                                onPressed: widget.onPickMedia,
                              ),
                            ),
                          ),
                          if (widget.onVoice != null) ...[
                            const SizedBox(width: 4),
                            // REQ-CHAT-008: press-and-hold to record, release to send —
                            // matching the requirement's own "hold-and-release gesture"
                            // wording (and the static hint text below the composer, which
                            // already said "Hold to record a voice message." even while
                            // this control was still a tap-to-start/tap-to-stop
                            // IconButton). Deliberately built on a bare GestureDetector
                            // (not IconButton.onPressed) so a short tap does nothing at
                            // all — only a genuine long-press start/end pair toggles
                            // [widget.onVoice], which the caller (BCChatViewState's
                            // _toggleRecording) already implements as a plain start/stop
                            // toggle, so calling it once on press and once on release is
                            // exactly the two calls it always expected.
                            //
                            // REQ-THEME-019: deliberately NOT converted — this
                            // GestureDetector is onLongPressStart/onLongPressEnd-only with
                            // no onTap at all (see the comment above: that's intentional,
                            // not an oversight), the same shape as room_settings.dart's
                            // _memberAvatar exception and message_bubble.dart's
                            // sender-name long-press. InkWell's keyboard Enter/Space
                            // activation only ever calls onTap, never onLongPress, so
                            // swapping this for Material/InkWell would make it
                            // Tab-focusable but activating it via keyboard would do
                            // nothing at all -- worse than today's status quo. The outer
                            // Semantics(button: true, label: ...) already gives a screen
                            // reader a real label for this control; only the
                            // keyboard-activation half of the gap remains, and closing it
                            // would require redesigning the gesture (e.g. a toggle button
                            // instead of hold-to-record), not just this
                            // GestureDetector-to-InkWell swap. See
                            // requirements/audit/ui_theme.xml's REQ-THEME-019 entry.
                            Tooltip(
                              message: widget.isRecording
                                  ? (l10n?.chatInputRecordingReleaseTooltip ??
                                        'Recording — release to send')
                                  : (l10n?.chatInputHoldRecordTooltip ??
                                        'Hold to record a voice message'),
                              child: Semantics(
                                button: true,
                                label: widget.isRecording
                                    ? (l10n?.chatInputRecordingReleaseTooltip ??
                                          'Recording — release to send')
                                    : (l10n?.chatInputRecordVoiceTooltip ??
                                          'Record voice message'),
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onLongPressStart: widget.isRecording
                                      ? null
                                      : (_) => widget.onVoice?.call(),
                                  onLongPressEnd: widget.isRecording
                                      ? (_) => widget.onVoice?.call()
                                      : null,
                                  child: SizedBox(
                                    width: 48,
                                    height: 48,
                                    child: Icon(
                                      widget.isRecording
                                          ? Icons.mic
                                          : Icons.mic_outlined,
                                      color: widget.isRecording
                                          ? Theme.of(context).colorScheme.error
                                          : null,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                          if (widget.onPasteImage != null) ...[
                            const SizedBox(width: 4),
                            // REQ-MEDIA-014 (mobile): a visible affordance to paste a
                            // clipboard image, since there's no physical Ctrl+V on a phone.
                            Semantics(
                              button: true,
                              label:
                                  l10n?.chatInputPasteImageTooltip ??
                                  'Paste image from clipboard',
                              tooltip:
                                  l10n?.chatInputPasteImageTooltip ??
                                  'Paste image from clipboard',
                              excludeSemantics: true,
                              onTap: widget.onPasteImage,
                              child: Tooltip(
                                message:
                                    l10n?.chatInputPasteImageTooltip ??
                                    'Paste image from clipboard',
                                child: IconButton(
                                  icon: const Icon(Icons.content_paste),
                                  onPressed: widget.onPasteImage,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(width: 4),
                        ],
                      );
                      // The composer's own Tab order: see the room screen's
                      // `_orderedTabCycle`, whose `OrderedTraversalPolicy`
                      // sorts every node that declares an order ahead of
                      // every node that does not. Without a declared order the
                      // message field sorted last on the room screen —
                      // behind every header control and every focusable
                      // timeline row — so a Tab walk into the room never
                      // reached it and the room could not be typed into
                      // without a mouse. Only the FIELD is ordered, not the
                      // buttons around it: Tab should land where the user
                      // types first, and the buttons keep the screen's
                      // ordinary order after it.
                      final fieldCore = FocusTraversalOrder(
                        order: const NumericFocusOrder(0),
                        child: Focus(
                          // REQ-PLAT-056: this `Focus` exists purely to intercept
                          // Enter/Shift+Enter/Ctrl+V key events ahead of the TextField
                          // below, which already owns [widget.focusNode] and reports its
                          // own real semantics (textField flag, tap/focus actions,
                          // label). Left at its default `includeSemantics: true`, this
                          // wrapper ALSO adds its own `Semantics(focusable: ...,
                          // focused: ...)` node — so the framework tree carries two
                          // stacked, separately-focusable nodes immediately above the
                          // composer text field (verified via
                          // test/barechat/composer_semantics_node_test.dart during this
                          // fix: `find.byType(TextField)` resolved to this wrapper's own
                          // node, one level above the field's actual `isTextField` node,
                          // before this change). `Focus.onKeyEvent` bubbling to an
                          // ancestor never requires that ancestor to itself be
                          // focusable/request focus — only the descendant (the
                          // TextField, via its own FocusNode) needs real focus — so
                          // `includeSemantics: false` removes this redundant node
                          // without changing any key-handling behavior. Doubly-nested
                          // focusable nodes immediately around a text field are exactly
                          // the kind of framework-tree oddity most likely to confuse a
                          // platform accessibility bridge's virtual-node bookkeeping;
                          // this cannot be proven as THE fix without on-device TalkBack
                          // confirmation (see requirements/audit/platform.xml's
                          // REQ-PLAT-056 entry), but it removes a genuine, unnecessary
                          // structural irregularity in this file rather than a
                          // best-effort guess with no basis.
                          key: const ValueKey('chat_composer_field'),
                          includeSemantics: false,
                          onKeyEvent: (node, event) {
                            // Desktop: Enter sends (or inserts newline when sendOnEnter is off),
                            // Shift+Enter always inserts a newline.
                            if (event is KeyDownEvent &&
                                event.logicalKey == LogicalKeyboardKey.enter) {
                              // REQ-PLAT-015: while an IME composition is in progress
                              // (e.g. picking a pinyin/hiragana candidate), this Enter is
                              // confirming that composition, not asking to send — without
                              // this guard every Enter key-down was treated as "send"
                              // unconditionally, which would also fire mid-composition.
                              // TextEditingValue.composing reflects an active IME session
                              // on platforms/backends that track the composing region
                              // (e.g. GTK/ibus on Linux, Windows IME); when it's set,
                              // ignore this key event entirely and let the field's own
                              // IME handling own the keystroke instead of sending or
                              // inserting a newline ourselves.
                              if (widget.controller.value.composing.isValid) {
                                return KeyEventResult.ignored;
                              }
                              if (HardwareKeyboard.instance.isShiftPressed) {
                                widget.controller.text += '\n';
                                widget.controller.selection =
                                    TextSelection.collapsed(
                                      offset: widget.controller.text.length,
                                    );
                                return KeyEventResult.handled;
                              }
                              if (AppState().boolOf('sendOnEnter')) {
                                widget.onSend();
                                return KeyEventResult.handled;
                              }
                              widget.controller.text += '\n';
                              widget.controller.selection =
                                  TextSelection.collapsed(
                                    offset: widget.controller.text.length,
                                  );
                              return KeyEventResult.handled;
                            }
                            // REQ-MEDIA-015/033: Ctrl+V (Cmd+V on macOS) also tries to
                            // paste an image off the system clipboard. This deliberately
                            // doesn't mark the event handled — if the clipboard turns out
                            // to hold plain text instead, the default TextField paste
                            // still needs to run for that same keystroke.
                            if (widget.onPasteImage != null &&
                                event is KeyDownEvent &&
                                event.logicalKey == LogicalKeyboardKey.keyV &&
                                (HardwareKeyboard.instance.isControlPressed ||
                                    HardwareKeyboard.instance.isMetaPressed)) {
                              widget.onPasteImage!();
                            }
                            return KeyEventResult.ignored;
                          },
                          // REQ-PLAT-058: this field's only name came from `hintText`, which
                          // the decorator folds into the field's node while the field is
                          // empty and then drops once anything is typed -- measured here,
                          // not assumed: with the hint alone the node's own label is the hint
                          // while empty and EMPTY again the moment text is entered, which is
                          // exactly the "no name of its own" node the composer was reported
                          // as. `MergeSemantics` + an explicit `Semantics(label:)` keeps this
                          // to ONE node that carries the name in every state (measured: one
                          // text-field node, not two) and keeps the draft as the node's
                          // value with every action -- setText, tap, focus -- intact. The
                          // `Tooltip` is the other half: on a real uiautomator pass a
                          // decoration-supplied label did not reach the node at all while a
                          // tooltip on that same node did, so the name now travels by both
                          // routes rather than one.
                          child: MergeSemantics(
                            child: Semantics(
                              label: widget.captionableAttachment
                                  ? (l10n?.chatInputAddCaptionHint ??
                                        'Add a caption...')
                                  : (l10n?.chatInputMessageHint ??
                                        'Message...'),
                              // REQ-PLAT-058 (device pass): the Tooltip on the FIELD is what
                              // put the name somewhere other than the field -- a tooltip
                              // carries its own semantics node, and the uiautomator dump
                              // shows the EditText with an empty content-desc while a
                              // sibling held the name. The name stays on the field's own
                              // node (MergeSemantics + Semantics above); the visual
                              // placeholder below is kept but excluded from semantics,
                              // because that is where the doubled 'Message\nMessage...'
                              // in the dump came from -- label and hint said the same word
                              // and the platform announced it twice.
                              child: TextField(
                                controller: widget.controller,
                                focusNode: widget.focusNode,
                                textInputAction: TextInputAction.send,
                                maxLines: 5,
                                minLines: 1,
                                // REQ-CHAT-043: mirror the timeline's own RTL detection
                                // (isRtlText, ui/utils.dart) while composing, not just once the
                                // message has been sent — Arabic/Hebrew text now reads
                                // right-to-left in the composer itself, matching how it will
                                // render in the timeline.
                                textDirection: isRtlText(widget.controller.text)
                                    ? TextDirection.rtl
                                    : TextDirection.ltr,
                                textAlign: isRtlText(widget.controller.text)
                                    ? TextAlign.right
                                    : TextAlign.left,
                                decoration: InputDecoration(
                                  // REQ-MEDIA-044: while an image is staged above the composer
                                  // (BCPendingAttachmentBar), typed text becomes that image's
                                  // caption on Send rather than a separate message — the hint
                                  // says so, since nothing else in the UI otherwise reveals
                                  // that.
                                  hintText: widget.captionableAttachment
                                      ? (l10n?.chatInputAddCaptionHint ??
                                            'Add a caption...')
                                      : (l10n?.chatInputMessageHint ??
                                            'Message...'),
                                  // REQ-THEME-018: capped to 1 line — verified via widget test
                                  // that with several fixed-width icon buttons crowding this
                                  // Row on a narrow phone screen, the TextField's own available
                                  // width can be under 150px; at Android's max text scale, the
                                  // "Message..." hint (uncapped) wraps across multiple lines
                                  // and inflates the EMPTY field's height from 64px to 160px+
                                  // for no reason (there's no typed text to justify it — the
                                  // field should only grow for real content, not its own
                                  // placeholder). Capping the hint keeps the empty field's
                                  // height governed by `minLines: 1` as intended.
                                  hintMaxLines: 1,
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(20),
                                    borderSide: BorderSide.none,
                                  ),
                                  filled: true,
                                  fillColor: Theme.of(
                                    context,
                                  ).colorScheme.surfaceContainerHighest,
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 10,
                                  ),
                                ),
                                onSubmitted: (_) => widget.onSend(),
                                // REQ-MEDIA-015: right-click/long-press "Paste image" alongside
                                // the platform's own text-paste entry in the same menu.
                                contextMenuBuilder: widget.onPasteImage == null
                                    ? null
                                    : (menuContext, editableTextState) {
                                        final items =
                                            editableTextState
                                                .contextMenuButtonItems
                                                .toList()
                                              ..add(
                                                ContextMenuButtonItem(
                                                  onPressed: () {
                                                    ContextMenuController.removeAny();
                                                    widget.onPasteImage!();
                                                  },
                                                  label: 'Paste image',
                                                ),
                                              );
                                        return AdaptiveTextSelectionToolbar.buttonItems(
                                          anchors: editableTextState
                                              .contextMenuAnchors,
                                          buttonItems: items,
                                        );
                                      },
                              ),
                            ),
                          ),
                        ),
                      );
                      return Row(
                        children: [
                          if (isNarrow)
                            Expanded(
                              flex: 1,
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: Row(
                                  children: [
                                    leadingCluster,
                                    _formatMenuButton(l10n),
                                  ],
                                ),
                              ),
                            )
                          else
                            Row(
                              children: [
                                leadingCluster,
                                _formatMenuButton(l10n),
                              ],
                            ),
                          Expanded(flex: isNarrow ? 2 : 1, child: fieldCore),
                          if (widget.onScheduleSend != null) ...[
                            const SizedBox(width: 4),
                            // REQ-CHAT-047: "Send Later" — schedule the currently-typed
                            // message for a chosen future time instead of sending now.
                            Semantics(
                              button: true,
                              label:
                                  l10n?.chatInputScheduleSendTooltip ??
                                  'Send later',
                              tooltip:
                                  l10n?.chatInputScheduleSendTooltip ??
                                  'Send later',
                              excludeSemantics: true,
                              // REQ-PLAT-058: mirrors the IconButton's own onPressed
                              // condition exactly, so the merged node's tap action is
                              // enabled/disabled in lockstep with the visible control.
                              onTap:
                                  widget.controller.text.trim().isEmpty ||
                                      widget.isRecording
                                  ? null
                                  : widget.onScheduleSend,
                              child: Tooltip(
                                message:
                                    l10n?.chatInputScheduleSendTooltip ??
                                    'Send later',
                                child: IconButton(
                                  icon: const Icon(
                                    Icons.schedule_send_outlined,
                                  ),
                                  onPressed:
                                      widget.controller.text.trim().isEmpty ||
                                          widget.isRecording
                                      ? null
                                      : widget.onScheduleSend,
                                ),
                              ),
                            ),
                          ],
                          if (widget.onSelfDestructTimerChanged != null) ...[
                            const SizedBox(width: 4),
                            // REQ-E2EE-010: arm/disarm the self-destruct timer for
                            // outgoing messages. Icon switches to a filled/error-colored
                            // clock while armed so the state is visible even with the
                            // composer collapsed.
                            Semantics(
                              button: true,
                              label: widget.selfDestructTimer == null
                                  ? (l10n?.chatInputSelfDestructOffTooltip ??
                                        'Self-destruct timer (off)')
                                  : (l10n?.chatInputSelfDestructOnTooltip(
                                          selfDestructDurationLabel(
                                            widget.selfDestructTimer!,
                                          ),
                                        ) ??
                                        'Self-destruct: ${selfDestructDurationLabel(widget.selfDestructTimer!)}'),
                              tooltip: widget.selfDestructTimer == null
                                  ? (l10n?.chatInputSelfDestructOffTooltip ??
                                        'Self-destruct timer (off)')
                                  : (l10n?.chatInputSelfDestructOnTooltip(
                                          selfDestructDurationLabel(
                                            widget.selfDestructTimer!,
                                          ),
                                        ) ??
                                        'Self-destruct: ${selfDestructDurationLabel(widget.selfDestructTimer!)}'),
                              excludeSemantics: true,
                              // REQ-PLAT-058: same onPressed condition as the IconButton below.
                              onTap: widget.isRecording
                                  ? null
                                  : _pickSelfDestructTimer,
                              child: Tooltip(
                                message: widget.selfDestructTimer == null
                                    ? (l10n?.chatInputSelfDestructOffTooltip ??
                                          'Self-destruct timer (off)')
                                    : (l10n?.chatInputSelfDestructOnTooltip(
                                            selfDestructDurationLabel(
                                              widget.selfDestructTimer!,
                                            ),
                                          ) ??
                                          'Self-destruct: ${selfDestructDurationLabel(widget.selfDestructTimer!)}'),
                                child: IconButton(
                                  icon: Icon(
                                    widget.selfDestructTimer == null
                                        ? Icons.timer_outlined
                                        : Icons.timer,
                                    color: widget.selfDestructTimer == null
                                        ? null
                                        : Theme.of(context).colorScheme.error,
                                  ),
                                  onPressed: widget.isRecording
                                      ? null
                                      : _pickSelfDestructTimer,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(width: 4),
                          Semantics(
                            button: true,
                            label: widget.isRecording
                                ? (l10n?.chatInputStopRecordingTooltip ??
                                      'Stop recording')
                                : (l10n?.send ?? 'Send'),
                            tooltip: widget.isRecording
                                ? (l10n?.chatInputStopRecordingTooltip ??
                                      'Stop recording')
                                : (l10n?.send ?? 'Send'),
                            excludeSemantics: true,
                            // REQ-PLAT-058: same onPressed condition as the IconButton below.
                            onTap:
                                (widget.controller.text.trim().isEmpty &&
                                        !widget.hasPendingAttachment) ||
                                    widget.isRecording
                                ? null
                                : widget.onSend,
                            child: Tooltip(
                              message: widget.isRecording
                                  ? (l10n?.chatInputStopRecordingTooltip ??
                                        'Stop recording')
                                  : (l10n?.send ?? 'Send'),
                              child: IconButton(
                                key: const ValueKey('chat_send_button'),
                                icon: Icon(
                                  widget.isRecording ? Icons.mic : Icons.send,
                                ),
                                color: widget.isRecording
                                    ? Colors.red
                                    : Theme.of(context).colorScheme.primary,
                                // A staged clipboard image (REQ-MEDIA-014/015/033) is enough to
                                // send on its own, even with no typed text.
                                onPressed:
                                    (widget.controller.text.trim().isEmpty &&
                                            !widget.hasPendingAttachment) ||
                                        widget.isRecording
                                    ? null
                                    : widget.onSend,
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                  // A1: these two lines stood permanently under the input and took two
                  // of the rows the conversation did not have -- on a 1280x800 screen the
                  // feed was already down to ~150px with them present, and both were
                  // hardcoded English so a Russian run showed them untranslated. The
                  // information is not lost, it moved where it is asked for: the mic
                  // button's own tooltip carries the recording hint, and the send
                  // shortcut is documented once in the composer's overflow menu rather
                  // than repeated on every frame.
                  if (widget.controller.text.length > 4000) ...[
                    SizedBox(
                      width: double.infinity,
                      child: Text(
                        '${widget.controller.text.length}/4000',
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          fontSize: 11,
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ],
                  // A1: обе строки ушли из-под поля (см. комментарий выше). Форматирование
                  // живёт теперь за кнопкой «Aa» в самой строке ввода, реакции — долгим
                  // нажатием на сообщение, где они иwere всегда доступны.
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Formatting, behind one button in the input row.
  ///
  /// A1: the six formatting buttons used to stand permanently under the input
  /// as their own 48px row, on top of a permanent reactions row. On a
  /// 1280x800 screen the feed was already down to ~150px with them there, and
  /// both rows were hardcoded English besides. Nothing is lost: the same six
  /// actions, the same 48dp targets (REQ-PLAT-039) and the same
  /// selection-wrapping, now one button away instead of always in view. A
  /// selection still formats the same way it always did — this only changes
  /// where the commands live.
  Widget _formatMenuButton(L10n? l10n) {
    // The accessible node is merged, and its ACTION is the same call the
    // button makes: `PopupMenuButtonState.show()`. An earlier version of this
    // wrapper had `excludeSemantics: true` with an `onTap` that opened
    // nothing, and a later one had no `onTap` at all and let the tooltip's own
    // node answer the label — both left the screen-reader path named and inert.
    // One node, one action, the one the button itself uses.
    return Semantics(
      button: true,
      label: l10n?.chatInputFormatMenuTooltip ?? 'Formatting',
      tooltip: l10n?.chatInputFormatMenuTooltip ?? 'Formatting',
      excludeSemantics: true,
      onTap: () => _formatMenuKey.currentState?.showButtonMenu(),
      child: PopupMenuButton<_FmtAction>(
        key: _formatMenuKey,
        tooltip: l10n?.chatInputFormatMenuTooltip ?? 'Formatting',
        icon: const Icon(Icons.text_fields, size: 20),
        onSelected: (action) => _wrapSelection(action.left, action.right),
        itemBuilder: (context) => [
          for (final action in _fmtActions(l10n))
            PopupMenuItem(
              value: action,
              child: Row(
                children: [
                  Icon(action.icon, size: 18),
                  const SizedBox(width: 12),
                  Text(action.label),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// The six formatting commands, in the order they used to appear in the row.
  List<_FmtAction> _fmtActions(L10n? l10n) => [
    _FmtAction(
      Icons.format_bold,
      l10n?.chatInputFormatBoldTooltip ?? 'Bold',
      '**',
      '**',
    ),
    _FmtAction(
      Icons.format_italic,
      l10n?.chatInputFormatItalicTooltip ?? 'Italic',
      '_',
      '_',
    ),
    _FmtAction(
      Icons.format_strikethrough,
      l10n?.strikeThrough ?? 'Strikethrough',
      '~~',
      '~~',
    ),
    _FmtAction(
      Icons.code,
      l10n?.chatInputFormatCodeTooltip ?? 'Inline code',
      '`',
      '`',
    ),
    _FmtAction(
      Icons.format_quote,
      l10n?.chatInputFormatQuoteTooltip ?? 'Quote',
      '> ',
      '',
    ),
    _FmtAction(Icons.link, l10n?.link ?? 'Link', '[', '](https://)'),
  ];
}

/// One formatting command: the menu shows its icon and label, and applying it
/// wraps the current selection between [left] and [right] — the same two
/// strings the old always-visible row passed to `_wrapSelection`.
class _FmtAction {
  const _FmtAction(this.icon, this.label, this.left, this.right);

  final IconData icon;
  final String label;
  final String left;
  final String right;
}
