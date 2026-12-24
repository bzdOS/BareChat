// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_ADAPTIVE_CHAT_SHELL
/// purpose: REQ-MISC-003 (FC #607 "A way to hide the side bar on the right"): a
/// settings-driven persistent room-list sidebar. Before this, BareChat had
/// no sidebar/split-view concept at all — opening a room always replaced the
/// whole screen with the chat, and the only way back to the list was the
/// AppBar's back arrow (or, now, the left-edge swipe gesture in
/// chat_view.dart). On wide screens, with the "Room list sidebar" setting
/// on, this instead keeps the room list visible alongside the open chat —
/// closer to how a desktop-class chat client lays out its own "one-size-
/// fits-all interface" complaint.
///
/// Narrow screens or the setting left off (the default) render exactly what
/// they always did — [chat] unchanged, full screen.
///
/// REQ-PLAT-039: the width breakpoint below is a real, working proxy for
/// "extra width is available", but it is not fold/hinge detection — a wide
/// tablet or desktop window gets the identical split, and a foldable device
/// whose unfolded width happens to fall under [wideBreakpoint] wouldn't get
/// it despite being unfolded. Where Android can report a real fold signal
/// (lib/barechat/features/fold_state.dart, backed by Jetpack WindowManager's
/// `FoldingFeature` API), this shell additionally treats a live "unfolded
/// like a book" signal (a vertical hinge, flat-open or held at an angle —
/// see [FoldSignal.isBookPosture]) as strong enough evidence on its own: it can
/// widen the effective breakpoint slightly (in case DPI/scale keeps the
/// unfolded width just under [wideBreakpoint]) and can show the split for
/// this session even when [enabled] (the persisted `roomListSidebar`
/// setting) is off. This is a deliberate, narrow choice, not a change to the
/// setting's default: unfolding never permanently flips `roomListSidebar` on
/// (that remains a product decision for the setting itself, out of this
/// shell's scope), but a strong-enough LIVE signal that this is a foldable
/// physically being used foldable-style is treated as reason enough to show
/// the layout for as long as that signal holds. Other platforms, and
/// Android devices/OS versions with no `androidx.window` fold data, simply
/// never see [FoldSignal.isBookPosture] true and fall back to the
/// pre-existing width-only behavior unchanged.
///
/// REQ-THEME-006: the sidebar's width is drag-resizable, not a fixed
/// constant — the divider between the sidebar and the chat is itself the
/// drag handle (a `MouseRegion` with a column-resize cursor wrapping a
/// `GestureDetector` that widens/narrows [AppState]'s persisted
/// `sidebarWidth` setting live as the user drags), clamped to the same
/// [minSidebarWidth]/[maxSidebarWidth] range as the equivalent Settings-page
/// slider (requirements/settings.xml's `sidebarWidth` entry), so the two
/// controls (drag vs. slider) can never disagree about valid bounds. The
/// chosen width persists across restarts via the same generic
/// AppState.setDouble/kSettings mechanism every other numeric setting
/// (chatAvatarSize, stickerSize, ...) already uses.
// END_ADAPTIVE_CHAT_SHELL
import 'dart:async';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/features/fold_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/widgets/shell_frame.dart';
import 'package:barechat/barechat/ui/widgets/shell_nav.dart';
import 'package:barechat/barechat/ui/widgets/shell_scope.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AdaptiveShellIds, AdaptiveShellKeys;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';

class AdaptiveChatShell extends StatefulWidget {
  /// Minimum width (logical pixels) the sidebar is offered at. Below this a
  /// persistent list would leave too little room for the chat itself, so we
  /// fall back to full-screen navigation regardless of the setting.
  static const double wideBreakpoint = 840;
  static const double defaultSidebarWidth = 340;
  static const double minSidebarWidth = 260;
  static const double maxSidebarWidth = 560;

  /// Minimum width left for the chat pane itself once the sidebar is
  /// showing — see `build`'s `maxAllowed` computation. Hoisted to a named
  /// constant (rather than staying a `build`-local literal) so
  /// [_AdaptiveChatShellState.foldOverrideMinWidth] can derive the
  /// absolute-floor width a live fold signal is allowed to override the
  /// breakpoint down to, without duplicating this number.
  static const double minChatWidth = 320;

  final Widget chat;

  /// DI seam for tests (same shape as story_visibility_settings.dart's
  /// `viewerBackend`): defaults to the real, backend-singleton-backed
  /// [BCChatList], which needs a live logged-in session a widget-test
  /// sandbox doesn't have. Overriding it lets tests exercise the actual
  /// layout decision (sidebar vs. full-screen) without pulling in a real
  /// backend just to prove which branch renders.
  final Widget? sidebar;

  /// Design system 0.9 shell (ShellFrame): render the list/chat split on any
  /// window wide enough, whatever the `roomListSidebar` setting says, since
  /// the three-column layout is the default there. The collapse button is not
  /// offered then; it would only flip a setting this mode ignores.
  final bool forceSplit;

  const AdaptiveChatShell({
    super.key,
    required this.chat,
    this.sidebar,
    this.forceSplit = false,
  });

  @override
  State<AdaptiveChatShell> createState() => _AdaptiveChatShellState();
}

class _AdaptiveChatShellState extends State<AdaptiveChatShell> {
  /// Live-dragged width, so the divider follows the pointer smoothly without
  /// round-tripping through SharedPreferences on every pixel of movement —
  /// only committed to AppState (see [_onDragEnd]) once the drag ends.
  double? _dragWidth;

  /// Width of the drag-handle column itself (see `build`'s `SizedBox(width:
  /// dividerWidth, ...)`) — subtracted from the "leave room for the chat"
  /// budget so [minChatWidth] is the chat pane's actual rendered width, not
  /// off by however wide the handle is.
  static const double dividerWidth = 8;

  /// Absolute floor width a live [FoldSignal.isBookPosture] signal is
  /// allowed to widen the effective breakpoint down to (see `build`'s
  /// `wide` computation) — the narrowest width the split view could ever
  /// render at all ([AdaptiveChatShell.minSidebarWidth] +
  /// [AdaptiveChatShell.minChatWidth] + [dividerWidth]), below which even a
  /// genuine book-posture unfold wouldn't leave room for a usable split.
  /// [AdaptiveChatShell.wideBreakpoint] itself stays the ordinary,
  /// width-only threshold for every device without fold data.
  static const double foldOverrideMinWidth =
      AdaptiveChatShell.minSidebarWidth +
      AdaptiveChatShell.minChatWidth +
      dividerWidth;

  /// Latest fold signal (REQ-PLAT-039) — seeded from [FoldState.current] so
  /// a shell mounted after Android has already reported one (the common
  /// case: [FoldState.init] runs once at app startup, long before any chat
  /// screen exists) reflects it from the very first frame, then kept live
  /// via [_foldSub].
  FoldSignal _foldSignal = FoldState.current;
  StreamSubscription<FoldSignal>? _foldSub;

  /// Set when the user taps the in-context collapse affordance (see
  /// `build`'s IconButton) while the split is showing purely because of a
  /// live [FoldSignal.isBookPosture] signal (the persisted `roomListSidebar`
  /// setting is off). Cleared as soon as the posture stops being — and
  /// later becomes again — a book posture, so a later fresh unfold still
  /// shows the split again rather than staying dismissed forever for the
  /// rest of the session.
  bool _foldOverrideDismissed = false;

  @override
  void initState() {
    super.initState();
    _foldSub = FoldState.onChange.listen(_onFoldSignal);
  }

  @override
  void dispose() {
    _foldSub?.cancel();
    _routeCtl?.dispose();
    super.dispose();
  }

  void _onFoldSignal(FoldSignal signal) {
    if (!mounted) return;
    setState(() {
      if (signal.isBookPosture != _foldSignal.isBookPosture) {
        _foldOverrideDismissed = false;
      }
      _foldSignal = signal;
    });
  }

  // AppState.doubleOf already falls back to kSettings' declared default
  // (340, requirements/settings.xml's `sidebarWidth` entry) whenever nothing
  // has been persisted yet, so this never needs its own sentinel/fallback.
  double get _persistedWidth => AppState().doubleOf(SettingKeys.sidebarWidth);

  void _onDragUpdate(DragUpdateDetails details, double maxAllowed) {
    final base = _dragWidth ?? _persistedWidth;
    final next = (base + details.delta.dx).clamp(
      AdaptiveChatShell.minSidebarWidth,
      maxAllowed < AdaptiveChatShell.maxSidebarWidth
          ? maxAllowed
          : AdaptiveChatShell.maxSidebarWidth,
    );
    setState(() => _dragWidth = next);
  }

  void _onDragEnd(DragEndDetails details) {
    final width = _dragWidth;
    if (width != null) {
      AppState().setDouble(SettingKeys.sidebarWidth, width);
    }
  }

  ShellController? _routeCtl;

  Widget _routeShell(BuildContext context) {
    final ctl = _routeCtl ??= ShellController();
    return ShellFrame(
      controller: ctl,
      initialPane: widget.chat,
      chats: BCChatList(shell: ctl),
      onExternalTab: (tab) => context.push(shellTabLocation(tab)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settingEnabled = AppState().boolOf(SettingKeys.roomListSidebar);
    final totalWidth = MediaQuery.sizeOf(context).width;
    final wideByWidth = totalWidth >= AdaptiveChatShell.wideBreakpoint;
    // REQ-PLAT-039: a live "unfolded like a book" signal (real Android
    // FoldingFeature data, not the width proxy — see this file's own
    // top-of-file doc comment) is treated as strong enough evidence on its
    // own that this is a foldable being used foldable-style: it can show
    // the split even when `settingEnabled` is off, and can count as "wide
    // enough" down to `foldOverrideMinWidth` even when the actual width
    // hasn't reached `wideBreakpoint` (a foldable's unfolded width can fall
    // under the breakpoint depending on DPI/scale). `_foldOverrideDismissed`
    // lets the in-context collapse button (below) suppress this specific
    // override for as long as the posture stays a book posture, without
    // touching the persisted setting when that isn't what triggered it.
    final bookPosture = _foldSignal.isBookPosture && !_foldOverrideDismissed;
    final enabled = widget.forceSplit || settingEnabled || bookPosture;
    // A forced split is the caller's decision on width: it has already
    // accounted for whatever chrome (a navigation rail) it took out of the
    // window before handing this shell the remainder, so re-testing the
    // remainder against the breakpoint here would drop the sidebar in the
    // band between wideBreakpoint and wideBreakpoint + that chrome.
    final wide =
        widget.forceSplit ||
        wideByWidth ||
        (bookPosture && totalWidth >= foldOverrideMinWidth);
    // Design system 0.9: on a room route (the real app, never a test or a
    // nested forced split) wide windows get the rail + list + pane shell
    // whatever the room-list-sidebar setting says.
    if (wide && !widget.forceSplit && widget.sidebar == null) {
      final router = GoRouter.maybeOf(context);
      final path = router?.routeInformationProvider.value.uri.path ?? '';
      if (path.startsWith('/bc/rooms/') && !path.substring(10).contains('/')) {
        return _routeShell(context);
      }
    }
    if (!enabled || !wide) return widget.chat;
    // Leave at least this much room for the chat pane itself — the drag
    // handle can't push the sidebar wide enough to squeeze the chat area
    // below a usable width, even on a window just barely past the
    // breakpoint.
    final maxAllowed =
        totalWidth - AdaptiveChatShell.minChatWidth - dividerWidth;
    final width = (_dragWidth ?? _persistedWidth).clamp(
      AdaptiveChatShell.minSidebarWidth,
      maxAllowed < AdaptiveChatShell.maxSidebarWidth
          ? maxAllowed
          : AdaptiveChatShell.maxSidebarWidth,
    );
    return Scaffold(
      // A Stack, not a bare Row, so the in-context collapse button below can
      // float near the divider at an absolute position independent of the
      // divider's own narrow (dividerWidth-wide) hit area — the divider
      // itself is far too narrow to host a properly touch-target-sized
      // button without changing its established visual width.
      body: Stack(
        children: [
          Row(
            children: [
              SizedBox(
                width: width,
                child: widget.sidebar ?? const BCChatList(),
              ),
              MouseRegion(
                cursor: SystemMouseCursors.resizeColumn,
                // REQ-THEME-019: deliberately NOT converted — a raw
                // `onHorizontalDragUpdate`-only resize handle with no `onTap`
                // at all, the same shape as image_editor.dart's crop-handle
                // exceptions. InkWell's Enter/Space activation only ever calls
                // `onTap`; there's no discrete "activate" semantics to give a
                // continuous drag surface. The sidebar is fully usable via
                // keyboard without resizing it (it defaults to a persisted
                // width — see `_persistedWidth`/AppState.sidebarWidth), and the
                // "in-context collapse button" `IconButton` a few lines below
                // already gives a Tab-reachable, Enter/Space-activatable way to
                // remove the sidebar entirely, so no keyboard user is ever
                // stuck unable to reach the chat pane because of this handle.
                // See REQ-THEME-019.
                child: withSemanticsId(AdaptiveShellIds.sidebarResizeHandle, GestureDetector(
                  key: AdaptiveShellKeys.sidebarResizeHandle,
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragUpdate: (d) => _onDragUpdate(d, maxAllowed),
                  onHorizontalDragEnd: _onDragEnd,
                  // The visual divider line is 1px, but the actual drag target is
                  // widened to dividerWidth — a 1px hit-area would be unusably
                  // precise for a real pointer/touch drag.
                  child: const SizedBox(
                    width: dividerWidth,
                    child: Center(child: VerticalDivider(width: 1)),
                  ),
                )),
              ),
              Expanded(child: widget.chat),
            ],
          ),
          // REQ-PLAT-039 (verify clause: "the conversation list can be
          // collapsed"): previously satisfied only via the Settings-page
          // toggle — this is the immediate in-context affordance, right next
          // to the divider it collapses. Always both clears the persisted
          // setting AND the fold-override dismissal flag on tap, regardless
          // of which one is actually responsible for the split showing right
          // now (either, both, or — after a future setting/signal change —
          // neither), so a single tap reliably collapses it either way.
          if (!widget.forceSplit)
          Positioned(
            top: 8,
            left: width - 4,
            child: withSemanticsIdAndTooltip(AdaptiveShellIds.sidebarCollapseButton, (maybeL10n(context)?.hideRoomListSidebarTooltip ?? 'Hide room list sidebar'), IconButton(
              key: AdaptiveShellKeys.sidebarCollapseButton,
              tooltip: (maybeL10n(context)?.hideRoomListSidebarTooltip ?? 'Hide room list sidebar'),
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: const Icon(Icons.first_page, size: 18),
              onPressed: () {
                AppState().setBool(SettingKeys.roomListSidebar, false);
                setState(() => _foldOverrideDismissed = true);
              },
            )),
          ),
        ],
      ),
    );
  }
}
