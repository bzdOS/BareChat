// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_SENDER

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/bc_long_press.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/avatar_ring.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';

/// Small palette of distinguishable sender colors.
/// Design-system 0.9 accent hues, so light, dark and OLED each get the
/// variant tuned for their background.
List<Color> _senderPalette(BCPalette p) => <Color>[
  p.red,
  p.violet,
  p.blue,
  p.acc,
  p.amber,
  p.slate,
  p.amberHi,
  p.acc2,
];

/// Deterministic color for a sender: same id maps to the same palette
/// entry for the whole app session.
Color senderColor(String? senderId, BCPalette palette) {
  final id = senderId ?? '';
  final colors = _senderPalette(palette);
  return colors[id.hashCode.abs() % colors.length];
}

/// Bridge name for a bridged message sender, or null for normal users.
/// See [bridgeNameFromUserId] (ui/utils.dart) for the id convention this
/// detects — shared with story_visibility_settings.dart's bridge warning.
String? bridgeNameOf(BCEvent event) =>
    bridgeNameFromUserId(event.senderId);

extension BubbleSender on BCMessageBubbleInputs {
  /// Shared Tooltip message / Semantics label for the header avatar's
  /// tappable region: the sender's name/id, plus a "tap to view profile"
  /// hint only when [onViewProfile] is actually wired up (so the hint is
  /// never misleading), plus a "new message" suffix when [isNew]. Factored
  /// out so the Tooltip (mouse hover) and Semantics (screen reader/keyboard)
  /// labels for REQ-THEME-019's InkWell fix stay identical by construction.
  String _avatarSemanticsLabel(
    VoidCallback? onViewProfile,
    bool isNew,
    L10n? l10n,
  ) {
    final name = event.senderName ?? event.senderId ?? '';
    final base = onViewProfile != null
        ? (l10n?.chatViewAvatarTapToViewProfile(name) ??
              '$name — tap to view profile')
        : name;
    if (!isNew) return base;
    return l10n?.chatViewAvatarNewMessageLabel(base) ?? '$base — new message';
  }

  // presenceColor/presenceLabel (REQ-CHAT-060) moved to ui/utils.dart as
  // top-level functions so REQ-MISC-003's chat-list presence dot
  // (chat_list_item.dart) can share the exact same color/label mapping
  // instead of duplicating it — this class's own uses below now call
  // those directly.

  /// Muted color for the small "Forwarded" tag above the body.
  Color forwardedTagColor(ThemeData theme) => outgoing
      ? theme.colorScheme.onPrimary
      : theme.colorScheme.onSurfaceVariant;

  /// Sender name (and bridge) above the first message of a run.
  Widget senderHeader(BuildContext context, {required ThemeData theme, required L10n? l10n, required Color color, required String? bridgeName}) =>
      Padding(
        // REQ-L10N-002: direction-aware (was physical `left`/`right`
        // tied to `outgoing`) — matches this Column's own
        // `crossAxisAlignment: outgoing ? end : start` above it, so
        // the inset from the screen edge lands on the correct side
        // once Directionality is RTL, not just in LTR.
        padding: EdgeInsetsDirectional.only(
          start: 0,
          end: outgoing ? BCTokens.space12 : 0,
          bottom: BCTokens.space2,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
                    child: withTooltipBoundary(Tooltip(
                      // FC: the header name is a hover target for the
                      // full Matrix ID; long-pressing it copies the ID
                      // to the clipboard (same gesture the reply-quote
                      // sender name uses), so the hint says so.
                      // REQ-THEME-019: NOT converted this pass — an
                      // onLongPress-only GestureDetector, same as the
                      // reply-quote sender name below. InkWell's
                      // keyboard Enter/Space activation only ever
                      // calls `onTap`, never `onLongPress`, so a naive
                      // GestureDetector->InkWell swap here would make
                      // this Tab-focusable but non-activatable via
                      // keyboard — worse than the status quo. Wiring
                      // `onTap` to the same copy action would fix
                      // that, but would also mean a plain tap here —
                      // inside the swipe-to-reply/tap-to-select
                      // gesture region — stops falling through to the
                      // ancestor's tap handling, a real behavior
                      // change too risky to make without deeper
                      // testing. See REQ-THEME-019.
                      excludeFromSemantics: true,
                      message:
                          l10n?.messageBubbleCopySenderIdTooltip(
                            event.senderId ?? '',
                          ) ??
                          '${event.senderId ?? ''} — long-press to copy sender ID',
                      child: GestureDetector(
                        // Long-press-only shortcut, not an accessibility
                        // tap target (it is ~17 dp tall and the visual is
                        // kept as is). The same "Copy sender ID" action
                        // is in the message menu, which is reachable by
                        // screen reader and keyboard.
                        excludeFromSemantics: true,
                        onLongPress: () {
                          bcHapticFeedback(); // REQ-PLAT-020
                          final id = event.senderId;
                          if (id == null || id.isEmpty) return;
                          Clipboard.setData(ClipboardData(text: id));
                          ScaffoldMessenger.of(context)
                            ..hideCurrentSnackBar()
                            ..showSnackBar(
                              SnackBar(
                                content: Text(
                                  l10n?.chatViewSenderIdCopiedMessage ??
                                      'Sender ID copied',
                                ),
                                duration: Duration(seconds: 2),
                              ),
                            );
                        },
                        // REQ-CHAT-038: no maxLines/ellipsis here — a
                        // very long or Unicode-heavy display name
                        // wraps onto another line (the enclosing Row
                        // has no fixed height, so this can't clip)
                        // rather than being cut off with "…", per the
                        // requirement's "display in full without
                        // overflow".
                        // the long-press target was 17dp
                        // high (Material asks 48). Same gesture, taller
                        // hit area; the name stays vertically centred.
                        child: ConstrainedBox(
                          key: const ValueKey('bubble_sender_chip'),
                          constraints: const BoxConstraints(minHeight: 48),
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            widthFactor: 1,
                            child: Text(
                          // REQ-MISC-010: a local nickname override
                          // (if the viewer set one for this sender)
                          // takes priority, then the room-member display
                          // name, then the localpart.
                          resolveNickname(
                            event.senderId,
                            AppState().nicknames,
                            (senderDisplayName != null &&
                                    senderDisplayName!.isNotEmpty)
                                ? senderDisplayName!
                                : shortSenderId(event.senderId ?? ''),
                          ),
                          style: TextStyle(
                            fontSize: BCTokens.sizeLabel,
                            color: color,
                            fontWeight: FontWeight.w600,
                          ),
                            ),
                          ),
                        ),
                      ),
                    )),
                  ),
            if (bridgeName != null)
              Padding(
                // REQ-L10N-002: direction-aware — same reasoning as
                // the "(redacted)" tag above.
                padding: const EdgeInsetsDirectional.only(start: BCTokens.space6),
                child: Tooltip(
                  message:
                      l10n?.chatViewRelayedThroughBridgeTooltip(
                        bridgeName,
                      ) ??
                      'This message was relayed through the $bridgeName bridge',
                  child: Text(
                    l10n?.chatViewViaBridgeLabel(bridgeName) ??
                        'via $bridgeName',
                    style: TextStyle(
                      fontSize: BCTokens.sizeMeta,
                      fontStyle: FontStyle.italic,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
          ],
        ),
      );

  /// The sender avatar beside an incoming bubble.
  Widget senderAvatar(BuildContext context, {required ThemeData theme, required L10n? l10n}) =>
      Padding(
        // REQ-L10N-002: direction-aware — this gap sits
        // between the avatar and the sender name that
        // follows it in reading order, so it needs to move
        // with the ambient Directionality (Row's own child
        // order already mirrors for free) rather than always
        // being a physical-right gap.
        padding: const EdgeInsetsDirectional.only(end: BCTokens.space2),
        child: SizedBox(
          width: 48,
          height: 48,
          child: Tooltip(
            // FC: discoverability hint for the existing
            // view-profile tap on the sender avatar. Only shown
            // when a profile callback is wired up, so the hint is
            // never misleading.
            // REQ-PLAT-025: the small "new" dot drawn over this
            // avatar (isNew, below) had no semantic label of its
            // own — folding its meaning into this Tooltip's
            // existing message (rather than nesting a second
            // Tooltip around just the dot) is the accessible
            // fix, since VoiceOver reads this whole tappable
            // avatar as one merged element regardless.
            message: _avatarSemanticsLabel(
              onViewProfile,
              isNew,
              l10n,
            ),
            // REQ-THEME-019: was a bare GestureDetector —
            // reachable by mouse/touch only, invisible to
            // keyboard focus traversal despite being the only
            // way to open a sender's profile. Same fix as
            // theme_settings.dart's swatches: Material + InkWell
            // is focusable and Enter/Space-activatable by
            // default. The avatar's own letter-fallback Text is
            // excluded from semantics so it doesn't duplicate
            // into this Semantics node's label (same reasoning
            // as image_filter_editor.dart's filter chips); the
            // presence dot keeps its own nested Tooltip label
            // since that's independent, not-always-present info.
            child: AvatarFocusRing(
              semanticsButton: onViewProfile != null,
              semanticsLabel: _avatarSemanticsLabel(
                onViewProfile,
                isNew,
                l10n,
              ),
              // REQ-THEME-019 (focus visibility, WCAG 2.1 SC
              // 2.4.7): was a plain Material/InkWell here.
              // Verified empirically (test/barechat/
              // focus_visibility_test.dart) that Tab-focusing
              // this InkWell repainted zero pixels within its
              // own bounds — this avatar's own content (border
              // ring + badges below) is fully opaque and
              // exactly fills the InkWell's ink-clip circle,
              // and Flutter's Material paints ink features
              // (splashes/hover/focus highlights) *underneath*
              // its child, not on top (see
              // `_RenderInkFeatures.paint` in the Flutter SDK's
              // material.dart: ink features paint first, then
              // `super.paint` paints the child) — so no
              // `focusColor` choice could ever make the
              // default highlight visible here, unlike the
              // color-only fixes elsewhere for this same
              // requirement. `AvatarFocusRing` below paints an
              // explicit ring driven by `InkWell`'s own
              // `onFocusChange` instead.
                onTap: () => onViewProfile?.call(),
                ringColor: theme.colorScheme.primary,
                // The 48dp box keeps the tap target; the visible circle sits
                // at its bottom, raised 8dp so it stays level with the footer
                // line (chat_open_ux_test bubble 10), instead of floating
                // mid-height of the whole bubble.
                child: Align(
                  alignment: AlignmentDirectional.bottomStart,
                  child: Padding(
                  padding: const EdgeInsets.only(bottom: BCTokens.space8),
                  child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    ExcludeSemantics(
                      child: Container(
                        padding: const EdgeInsets.all(1),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: senderColor(event.senderId, BCPalette.of(context)),
                            width: 2,
                          ),
                        ),
                        child: BCAvatar(
                          radius: 8,
                          avatarUrl: senderAvatarUrl,
                          name: avatarInitialName(event.senderName, event.senderId),
                          resolveMxc: resolveMxc,
                        ),
                      ),
                    ),
                    if (isNew)
                      Positioned(
                        top: -2,
                        right: -2,
                        child: Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    // REQ-CHAT-060: sender presence dot (online/
                    // away/offline), bottom-right of the avatar so
                    // it doesn't collide with the top-right "new
                    // message" dot above.
                    if (presenceColor(senderPresence, BCPalette.of(context)) != null)
                      Positioned(
                        bottom: -1,
                        right: -1,
                        child: Tooltip(
                          message: presenceLabel(senderPresence, maybeL10n(context)),
                          child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: presenceColor(
                                senderPresence,
                                BCPalette.of(context),
                              ),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: theme.colorScheme.surface,
                                width: 1.5,
                              ),
                            ),
                          ),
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
