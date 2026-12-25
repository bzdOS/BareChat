// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_CHAT_INPUT
/// purpose: Input bar + reply preview bar for chat view.
// END_CHAT_INPUT
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/devtools/input_trace.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatIds, ChatKeys;
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:barechat/barechat/ui/widgets/bc_state_icon.dart';

/// The send dialog's "Remove metadata" switch (docs/adr-local-history.md D7).
/// Off by default: files go out with their EXIF unless the user turns it on.
class BCRemoveMetadataToggle extends StatelessWidget {
  final bool value;
  final ValueChanged<bool> onChanged;
  const BCRemoveMetadataToggle({
    super.key,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return withSemanticsId(ChatIds.removeMetadataToggle, SwitchListTile(
      dense: true,
      key: ChatKeys.removeMetadataToggle,
      title: Text(L10n.of(context).removeMetadata),
      value: value,
      onChanged: onChanged,
    ));
  }
}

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
                  (maybeL10n(context)?.composerPastedImage ?? 'Pasted image'),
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
              message: Localizations.of<L10n>(context, L10n)?.composerEditImageTooltip ?? 'Edit image (crop, rotate, filter)',
              child: withSemanticsId(ChatIds.attachmentEdit, IconButton(
                icon: const BCIcon(BCIcons.sliders, size: 20),
                onPressed: onEdit,
                padding: EdgeInsets.zero,
                // REQ-PLAT-039: an explicit 48dp minimum tap target — the
                // icon itself stays small (visually unchanged), only the
                // invisible hit area grows, since this bar's height isn't
                // otherwise constrained.
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              )),
            ),
          const SizedBox(width: 4),
          Tooltip(
            message: Localizations.of<L10n>(context, L10n)?.composerRemoveAttachmentTooltip ?? 'Remove attachment',
            child: withSemanticsId(ChatIds.attachmentRemove, IconButton(
              icon: const BCIcon(BCIcons.x, size: 18),
              onPressed: onCancel,
              padding: EdgeInsets.zero,
              // REQ-PLAT-039: see the Edit button above.
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            )),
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
/// Shown from the moment a pick takes noticeably long until the files are
/// above the composer.
class BCPreparingFilesBar extends StatelessWidget {
  const BCPreparingFilesBar({super.key, required this.onCancel});

  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = maybeL10n(context);
    final cancel = l10n?.cancel ?? 'Cancel';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Semantics(
              identifier: ChatIds.preparingFiles,
              container: true,
              liveRegion: true,
              child: Text(
                l10n?.chatViewPreparingFiles ?? 'Preparing files…',
                key: ChatKeys.preparingFiles,
              ),
            ),
          ),
          Semantics(
            identifier: ChatIds.cancelPreparingFiles,
            container: true,
            child: IconButton(
              key: ChatKeys.cancelPreparingFiles,
              tooltip: cancel,
              icon: const BCIcon(BCIcons.x),
              onPressed: onCancel,
            ),
          ),
        ],
      ),
    );
  }
}

class BCPendingFilesBar extends StatelessWidget {
  final List<BCPendingFileInfo> files;
  final void Function(int index) onRemove;
  const BCPendingFilesBar({
    super.key,
    required this.files,
    required this.onRemove,
  });

  static BCGlyph _iconFor(String msgtype) {
    switch (msgtype) {
      case 'm.image':
        return BCIcons.image;
      case 'm.video':
        return BCIcons.video;
      default:
        return BCIcons.file;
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
                BCIcon(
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
                  message: Localizations.of<L10n>(context, L10n)?.composerRemoveAttachmentTooltip ?? 'Remove attachment',
                  child: IconButton(
                    icon: const BCIcon(BCIcons.x, size: 18),
                    onPressed: () => onRemove(i),
                    padding: EdgeInsets.zero,
                    // REQ-PLAT-039: see BCPendingAttachmentBar's own remove
                    // button above for why this is explicit.
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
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

  /// True when the bar shows the message being edited rather than one being
  /// replied to: it takes the "Editing" look and the "Cancel editing" tooltip.
  /// Decided by this flag, not by the label text, which is localised.
  final bool editing;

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
    this.editing = false,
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
    // The bar is told it edits; the label text is localised and cannot say.
    final isEditing = editing || label == 'Editing';
    final storyCaption = body.isNotEmpty ? body : (maybeL10n(context)?.composerStoryFallbackCaption ?? 'Story');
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
                isEditing
                    ? Text(
                        label,
                        style: TextStyle(
                          fontSize: 11,
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      )
                    // container: true on each Tooltip of this bar: one semantics
                    // node holds one traversalParentIdentifier, so two Tooltips
                    // merged into one node orphan the second's overlay node.
                    : Semantics(
                        container: true,
                        child: Tooltip(
                          message: isStory
                              ? (maybeL10n(context)?.composerReplyingToStoryTooltip ?? 'Replying to a story')
                              : (maybeL10n(context)?.composerReplyingToMessageTooltip ?? 'Replying to a message'),
                          child: Text(
                            isStory
                                ? (maybeL10n(context)?.composerReplyingToStoryLabel ?? '$label story')
                                : label,
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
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
          Semantics(
            container: true,
            child: Tooltip(
              message: isEditing
                  ? (maybeL10n(context)?.composerCancelEditingTooltip ?? 'Cancel editing')
                  : (maybeL10n(context)?.composerCancelReplyTooltip ?? 'Cancel reply'),
              child: withSemanticsId(ChatIds.replyCancel, IconButton(
                icon: const BCIcon(BCIcons.x, size: 18),
                onPressed: onCancel,
                padding: EdgeInsets.zero,
                // REQ-PLAT-039: 48dp minimum tap target (icon stays visually
                // the same size — see BCPendingAttachmentBar above).
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              )),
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
    child: BCIcon(
      BCIcons.book,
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
String selfDestructDurationLabel(Duration d, [L10n? l10n]) {
  if (l10n != null) {
    if (d.inSeconds < 60) return l10n.selfDestructSeconds(d.inSeconds);
    if (d.inMinutes < 60) return l10n.selfDestructMinutes(d.inMinutes);
    if (d.inHours < 24) return l10n.selfDestructHours(d.inHours);
    return l10n.selfDestructDays(d.inDays);
  }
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
    final l10n = Localizations.of<L10n>(context, L10n);
    return Container(
      color: theme.colorScheme.errorContainer.withValues(alpha: 0.4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Icon(Icons.timer_outlined, size: 18, color: theme.colorScheme.error),
          const SizedBox(width: 8),
          Expanded(
            child: Tooltip(
              message: l10n?.selfDestructCopiesMayRemainNote ??
                  'No guarantee: BareChat hides the message when the timer ends '
                      'and asks the server to delete it if you have this chat '
                      'open then or open it later. Copies may remain, and other '
                      'apps may keep showing it.',
              child: Text(
                l10n?.selfDestructBarText(selfDestructDurationLabel(duration, l10n)) ??
                    'Self-destruct: disappears ${selfDestructDurationLabel(duration)} after sending',
                style: TextStyle(
                  fontSize: 12,
                  color: theme.colorScheme.onErrorContainer,
                ),
              ),
            ),
          ),
          Tooltip(
            message: l10n?.selfDestructTurnOffTooltip ?? 'Turn off self-destruct',
            child: IconButton(
              icon: const BCIcon(BCIcons.x, size: 18),
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              onPressed: onCancel,
            ),
          ),
        ],
      ),
    );
  }
}

/// What the composer's single primary control is right now. The icon, the
/// onPressed/onTap action, the semantic label and tooltip and the hover tooltip
/// are all derived from this one value, so they cannot disagree.
enum _PrimaryAction { stopRecording, send, sendDisabled, recordVoice }

class BCInputBar extends StatefulWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onSend;
  final VoidCallback? onPickMedia;
  final VoidCallback? onEmoji;
  final VoidCallback? onVoice;

  /// A press held on the microphone was let go; null falls back to [onVoice].
  final VoidCallback? onVoiceHoldEnd;
  final bool isRecording;

  /// Picked files are still being made ready: the empty composer must not offer
  /// to record a voice message then.
  final bool preparingFiles;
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

  /// A bar with the message field and Send only: no emoji/sticker, attach or
  /// formatting buttons, no voice. For a conversation that takes text and
  /// nothing else (the agent chat), so it looks and types like the room chat.
  /// A [textOnly] bar needs no [onPickMedia].
  final bool textOnly;

  /// Replaces the field's placeholder and its accessible name ("Message...").
  final String? hintText;

  /// False greys Send out even when there is text (a reply is being written).
  final bool sendEnabled;

  /// Test/automation handles of a bar that is not the room composer: the key
  /// of the [TextField], the semantics identifier of the field and of the
  /// Send button, the key of the Send button. Each defaults to the room
  /// composer's own.
  final Key? textFieldKey;
  final String? fieldSemanticsId;
  final Key? sendKey;
  final String? sendSemanticsId;

  const BCInputBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.onSend,
    this.onPickMedia,
    this.textOnly = false,
    this.hintText,
    this.sendEnabled = true,
    this.textFieldKey,
    this.fieldSemanticsId,
    this.sendKey,
    this.sendSemanticsId,
    this.onEmoji,
    this.onVoice,
    this.onVoiceHoldEnd,
    this.onSticker,
    this.isRecording = false,
    this.preparingFiles = false,
    this.onPasteImage,
    this.hasPendingAttachment = false,
    this.captionableAttachment = false,
    this.onScheduleSend,
    this.selfDestructTimer,
    this.onSelfDestructTimerChanged,
  }) : assert(
         textOnly || onPickMedia != null,
         'a bar with attach needs onPickMedia',
       );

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
  /// The composer field has one quiet frame in every state, its corner from
  /// the theme; focus is shown by the line under the row (ComposerFocusRing).
  InputBorder? _fieldFrame(BuildContext context) => Theme.of(context)
      .inputDecorationTheme
      .border
      ?.copyWith(borderSide: BorderSide(color: BCPalette.of(context).bd));

  /// A finger or the mouse button is holding the microphone.
  bool _holding = false;

  _PrimaryAction get _primaryAction {
    if (widget.isRecording) return _PrimaryAction.stopRecording;
    // A staged attachment is sent as is, with or without a caption.
    if (!widget.sendEnabled) return _PrimaryAction.sendDisabled;
    if (widget.hasPendingAttachment) return _PrimaryAction.send;
    if (widget.controller.text.trim().isEmpty) {
      return widget.onVoice != null && !widget.preparingFiles
          ? _PrimaryAction.recordVoice
          : _PrimaryAction.sendDisabled;
    }
    return _PrimaryAction.send;
  }

  Widget _buildPrimaryActionButton(BuildContext context, L10n? l10n) {
    final action = _primaryAction;
    final stop = l10n?.chatInputStopRecordingTooltip ?? 'Stop recording';
    final record = l10n?.chatInputRecordVoiceTooltip ?? 'Record voice message';
    final send = l10n?.send ?? 'Send';
    final sendLater = widget.onScheduleSend != null
        ? (l10n?.chatInputScheduleSendTooltip ?? 'Send later')
        : send;
    final VoidCallback? onTap;
    final BCGlyph icon;
    final String label;
    final String semanticTooltip;
    final String hoverTooltip;
    switch (action) {
      case _PrimaryAction.stopRecording:
        onTap = widget.onVoice;
        icon = BCIcons.mic;
        label = semanticTooltip = hoverTooltip = stop;
      case _PrimaryAction.recordVoice:
        onTap = widget.onVoice;
        icon = BCIcons.mic;
        label = semanticTooltip = hoverTooltip = record;
      case _PrimaryAction.send:
        onTap = widget.onSend;
        icon = BCIcons.send;
        label = hoverTooltip = send;
        semanticTooltip = sendLater;
      case _PrimaryAction.sendDisabled:
        onTap = null;
        icon = BCIcons.send;
        label = hoverTooltip = send;
        semanticTooltip = sendLater;
    }
    // "Send later": a long press with a finger, the right button with a mouse.
    final schedule = action == _PrimaryAction.send &&
            !widget.hasPendingAttachment &&
            widget.controller.text.trim().isNotEmpty
        ? widget.onScheduleSend
        : null;
    // The recognizer keeps these callbacks across the rebuild that turns the
    // microphone into "stop", or the release would be lost.
    final voice = action == _PrimaryAction.recordVoice ||
        action == _PrimaryAction.stopRecording;
    final GestureLongPressStartCallback? holdStart = schedule != null
        ? (_) => schedule()
        : voice
        ? (_) {
            _holding = true;
            if (action == _PrimaryAction.recordVoice) widget.onVoice?.call();
          }
        : null;
    return withHoverTooltip(hoverTooltip, Semantics(
      identifier: widget.sendSemanticsId ?? ChatIds.chatSendButton,
      button: true,
      label: label,
      tooltip: semanticTooltip,
      excludeSemantics: true,
      // REQ-PLAT-058: same action as the IconButton below.
      onTap: onTap,
      onLongPress: schedule,
      child: Tooltip(
        message: hoverTooltip,
        // Desktop's compact visual density shrinks a bare IconButton to
        // 40x40, under the 48dp Material tap-target minimum; the neighbouring
        // composer buttons pin 48x48 the same way.
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onLongPressStart: holdStart,
          onLongPressEnd: voice
              ? (_) {
                  if (!_holding) return;
                  _holding = false;
                  (widget.onVoiceHoldEnd ?? widget.onVoice)?.call();
                }
              : null,
          onSecondaryTap: schedule,
          child: SizedBox(
            width: 48,
            height: 48,
            // Centred: the box is the target, the circle keeps its 38.
            child: Center(child: IconButton(
              key: widget.sendKey ?? ChatKeys.chatSendButton,
              icon: BCIcon(icon),
              style: IconButton.styleFrom(
                backgroundColor: action == _PrimaryAction.stopRecording
                    ? BCPalette.of(context).red
                    : Theme.of(context).colorScheme.primary,
                foregroundColor: Theme.of(context).colorScheme.onPrimary,
                disabledBackgroundColor: BCPalette.of(context).sur2,
                disabledForegroundColor: BCPalette.of(context).ink3,
                shape: const CircleBorder(),
                // A 38 circle inside the 48 target.
                fixedSize: const Size.square(38),
                minimumSize: const Size.square(38),
                tapTargetSize: MaterialTapTargetSize.padded,
                visualDensity: VisualDensity.standard,
              ),
              onPressed: onTap,
            )),
          ),
        ),
      ),
    ));
  }

  void _onText() {
    if (mounted) setState(() {});
  }

  // REQ-PLAT-064: remember that a focus change preceded any connection change.
  void _onFocusTrace() => InputTrace.noteCause('focus');

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onText);
    widget.focusNode.addListener(_onFocusTrace);
  }

  @override
  void didUpdateWidget(BCInputBar old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      old.focusNode.removeListener(_onFocusTrace);
      widget.focusNode.addListener(_onFocusTrace);
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocusTrace);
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

  /// Same idea for the emoji/stickers menu, so its semantics node opens it.
  final _emojiMenuKey = GlobalKey<PopupMenuButtonState<bool>>();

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
            withSemanticsId(ChatIds.selfDestructOff, ListTile(
              leading: const Icon(Icons.timer_off_outlined),
              title: Text(Localizations.of<L10n>(ctx, L10n)?.stateOff ?? 'Off'),
              selected: widget.selfDestructTimer == null,
              onTap: () => Navigator.pop(ctx, _selfDestructOff),
            )),
            for (final d in kSelfDestructPresets)
              ListTile(
                leading: const Icon(Icons.timer_outlined),
                title: Text(
                  Localizations.of<L10n>(ctx, L10n)?.selfDestructDisappearsAfter(
                        selfDestructDurationLabel(d, Localizations.of<L10n>(ctx, L10n)),
                      ) ??
                      'Disappears after ${selfDestructDurationLabel(d)}',
                ),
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
    // REQ-PLAT-064: lengths only, emitted when a value changed.
    InputTrace.noteCause('rebuild');
    InputTrace.traceComposer(
      widget.controller.value,
      widget.focusNode.hasFocus,
    );
    return Container(
      decoration: BoxDecoration(
        color: BCPalette.of(context).sur,
        border: Border(top: BorderSide(color: BCPalette.of(context).bd)),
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
                  // scroll, not clip) and the field keeps a 3:1 share of what's left;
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
                          withHoverTooltip(l10n?.chatInputEmojiStickersTooltip ?? 'Emoji and stickers', Semantics(
                            identifier: ChatIds.chatComposerEmojiStickers,
                            button: true,
                            label:
                                l10n?.chatInputEmojiStickersTooltip ??
                                'Emoji and stickers',
                            tooltip:
                                l10n?.chatInputEmojiStickersTooltip ??
                                'Emoji and stickers',
                            excludeSemantics: true,
                            onTap: widget.onSticker == null
                                ? widget.onEmoji
                                : () => _emojiMenuKey.currentState
                                      ?.showButtonMenu(),
                            child: SizedBox(
                              width: 48,
                              height: 48,
                              // 9c09f7de dropped the dedicated sticker button
                              // and left stickers with no way in. The button
                              // is already named "Emoji and stickers", so it
                              // now offers both as a two-entry menu instead
                              // of growing the row back. Without an
                              // onSticker it stays a plain emoji button.
                              child: widget.onSticker == null
                                  ? IconButton(
                                      icon: const BCIcon(
                                        BCIcons.smile,
                                      ),
                                      onPressed: widget.onEmoji,
                                    )
                                  : PopupMenuButton<bool>(
                                      key: _emojiMenuKey,
                                      tooltip:
                                          l10n?.chatInputEmojiStickersTooltip ??
                                          'Emoji and stickers',
                                      icon: const BCIcon(
                                        BCIcons.smile,
                                      ),
                                      onSelected: (sticker) => sticker
                                          ? widget.onSticker?.call()
                                          : widget.onEmoji?.call(),
                                      itemBuilder: (context) => [
                                        PopupMenuItem(
                                          key: ChatKeys.chatComposerEmojiEntry,
                                          value: false,
                                          enabled: widget.onEmoji != null,
                                          child: Semantics(identifier: ChatIds.chatComposerEmojiEntry, child: Row(
                                            children: [
                                              const BCIcon(
                                                BCIcons.smile,
                                                size: 18,
                                              ),
                                              const SizedBox(width: 12),
                                              Text(l10n?.emojis ?? 'Emojis'),
                                            ],
                                          )),
                                        ),
                                        PopupMenuItem(
                                          key: ChatKeys.chatComposerStickerEntry,
                                          value: true,
                                          child: Semantics(identifier: ChatIds.chatComposerStickerEntry, child: Row(
                                            children: [
                                              const BCIcon(
                                                BCIcons.sticker,
                                                size: 18,
                                              ),
                                              const SizedBox(width: 12),
                                              Text(
                                                l10n?.chatInputStickersTooltip ??
                                                    'Stickers',
                                              ),
                                            ],
                                          )),
                                        ),
                                      ],
                                    ),
                            ),
                          )),
                          const SizedBox(width: 4),
                          Semantics(
                            identifier: ChatIds.chatComposerAttachFile,
                            button: true,
                            label:
                                l10n?.chatInputAttachFileTooltip ??
                                'Attach a file',
                            tooltip:
                                l10n?.chatInputAttachFileTooltip ??
                                'Attach a file',
                            excludeSemantics: true,
                            onTap: widget.onPickMedia,
                            child: SizedBox(
                              width: 48,
                              height: 48,
                              child: IconButton(
                                key: ChatKeys.chatComposerAttachFile,
                                icon: const BCIcon(BCIcons.clip),
                                onPressed: widget.onPickMedia,
                              ),
                            ),
                          ),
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
                        child: withSemanticsId(widget.fieldSemanticsId ?? ChatIds.chatComposerField, Focus(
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
                          // confirmation (see REQ-PLAT-056), but it removes a genuine, unnecessary
                          // structural irregularity in this file rather than a
                          // best-effort guess with no basis.
                          key: ChatKeys.chatComposerField,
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
                              if (AppState().boolOf(SettingKeys.sendOnEnter)) {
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
                          child: mergedControlSemantics(
                            'composer-field',
                            Semantics(
                              label: widget.hintText ??
                                  (widget.captionableAttachment
                                      ? (l10n?.chatInputAddCaptionHint ??
                                            'Add a caption...')
                                      : (l10n?.chatInputMessageHint ??
                                            'Message...')),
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
                                key: widget.textFieldKey,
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
                                  hintText: widget.hintText ??
                                      (widget.captionableAttachment
                                          ? (l10n?.chatInputAddCaptionHint ??
                                                'Add a caption...')
                                          : (l10n?.chatInputMessageHint ??
                                                'Message...')),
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
                                  enabledBorder: _fieldFrame(context),
                                  focusedBorder: _fieldFrame(context),
                                  filled: true,
                                  fillColor: BCPalette.of(context).bg1,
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
                                                  label:
                                                      Localizations.of<L10n>(
                                                        menuContext,
                                                        L10n,
                                                      )?.chatInputPasteImageTooltip ??
                                                      'Paste image',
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
                        )),
                      );
                      return Row(
                        children: [
                          if (widget.textOnly)
                            const SizedBox(width: 8)
                          else if (isNarrow)
                            // Emoji and attach stay whole; formatting is
                            // one scroll away.
                            SizedBox(
                              width: 100,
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
                          Expanded(child: fieldCore),
                          const SizedBox(width: 4),
                          _buildPrimaryActionButton(context, l10n),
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
    return withHoverTooltip(l10n?.chatInputFormatMenuTooltip ?? 'Formatting', Semantics(
      identifier: ChatIds.chatComposerFormatting,
      button: true,
      label: l10n?.chatInputFormatMenuTooltip ?? 'Formatting',
      tooltip: l10n?.chatInputFormatMenuTooltip ?? 'Formatting',
      excludeSemantics: true,
      onTap: () => _formatMenuKey.currentState?.showButtonMenu(),
      child: SizedBox(
        width: 48,
        height: 48,
        child: PopupMenuButton<_FmtAction>(
          key: _formatMenuKey,
          tooltip: l10n?.chatInputFormatMenuTooltip ?? 'Formatting',
          icon: const Icon(Icons.text_fields_outlined, size: 20),
          onSelected: (action) => _wrapSelection(action.left, action.right),
          itemBuilder: (context) => [
            for (final action in _fmtActions(l10n))
              PopupMenuItem(
                value: action,
                child: Row(
                  children: [
                    BCIcon(action.icon, size: 18),
                    const SizedBox(width: 12),
                    Text(action.label),
                  ],
                ),
              ),
            if (widget.onSelfDestructTimerChanged != null)
              PopupMenuItem(
                value: null,
                onTap: _pickSelfDestructTimer,
                child: Semantics(identifier: ChatIds.composerSelfDestruct, child: Row(
                  children: [
                    BCStateIcon(
                      on: widget.selfDestructTimer != null,
                      child: const Icon(Icons.timer_outlined, size: 18),
                    ),
                    const SizedBox(width: 12),
                    // Flexible: the label grows with the armed duration and
                    // must ellipsize inside the menu's width, not overflow it.
                    Flexible(
                      child: Text(
                        widget.selfDestructTimer == null
                            ? (l10n?.selfDestructMenuOff ?? 'Self-destruct (off)')
                            : (l10n?.selfDestructMenuOn(
                                    selfDestructDurationLabel(widget.selfDestructTimer!, l10n),
                                  ) ??
                                  'Self-destruct: ${selfDestructDurationLabel(widget.selfDestructTimer!)}'),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                )),
              ),
          ],
        ),
      ),
    ));
  }

  /// The six formatting commands, in the order they used to appear in the row.
  List<_FmtAction> _fmtActions(L10n? l10n) => [
    _FmtAction(
      BCIcons.bold,
      l10n?.chatInputFormatBoldTooltip ?? 'Bold',
      '**',
      '**',
    ),
    _FmtAction(
      BCIcons.italic,
      l10n?.chatInputFormatItalicTooltip ?? 'Italic',
      '_',
      '_',
    ),
    _FmtAction(
      BCIcons.strikethrough,
      l10n?.strikeThrough ?? 'Strikethrough',
      '~~',
      '~~',
    ),
    _FmtAction(
      BCIcons.code,
      l10n?.chatInputFormatCodeTooltip ?? 'Inline code',
      '`',
      '`',
    ),
    _FmtAction(
      BCIcons.quote,
      l10n?.chatInputFormatQuoteTooltip ?? 'Quote',
      '> ',
      '',
    ),
    _FmtAction(BCIcons.link, l10n?.link ?? 'Link', '[', '](https://)'),
  ];
}

/// One formatting command: the menu shows its icon and label, and applying it
/// wraps the current selection between [left] and [right] — the same two
/// strings the old always-visible row passed to `_wrapSelection`.
class _FmtAction {
  const _FmtAction(this.icon, this.label, this.left, this.right);

  final BCGlyph icon;
  final String label;
  final String left;
  final String right;
}
