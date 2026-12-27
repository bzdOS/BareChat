// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SPACES_SIDEBAR
/// purpose: REQ-ROOM-020: a persistent, always-visible sidebar showing the user's
/// spaces AND their sub-spaces as a scrollable hierarchy — the concrete
/// surface this requirement's `<verify>` clause names ("scroll through a
/// spaces sidebar containing sub-spaces") and that neither the "Spaces"
/// filter chip inside the flat chat list (chat_list.dart) nor the
/// full-screen lib/barechat/ui/space_browser.dart (a push-navigation drill,
/// one space at a time) actually provide — the spaces sidebar fills exactly that gap.
///
/// v1 scope, stated honestly (what is still missing is listed below):
///  - Shows top-level joined spaces (a space not itself listed as a child
///    of any other joined space; the core's chat list state decides which
///    these are and their order, `top_level_spaces`) as the sidebar's root
///    entries.
///  - Each space can be expanded in place to reveal its direct children —
///    both sub-spaces (further expandable, recursively) and sub-rooms —
///    entirely from [BCRoom.spaceChildren], which is already synced
///    locally on every space room (native/barechat_core/src/lib.rs's
///    `room_to_json` populates it for every synced space), so this needs
///    no new FFI call and updates live via BareChatBackend's existing
///    change notifications, same as the rest of the chat list.
///  - Depth is not capped in code (the recursion just keeps going, guarded
///    against cycles below) — REQ-ROOM-036 exercised this to 4 levels deep
///    with a real fixture (`spaces_sidebar_test.dart`'s "renders correctly
///    4 levels deep" case), not just the original 2.
///  - REQ-ROOM-036: children now respect any admin-set `m.space.child`
///    `order` field rather than arbitrary sync order — see
///    [_BCSpacesSidebarState._maybeFetchOrder]/`_applyAdminOrder` below.
///  - REQ-ROOM-036: the rail is drag-resizable and can be collapsed, via
///    [BCSpacesRailShell] — see its own doc comment.
///  - Known edge case: the core's top-level rule treats
///    any space appearing in its own `spaceChildren` — directly (a
///    self-loop) or via a closed cycle with no other top-level entry point
///    — as "already has a dedicated entry point elsewhere", so it has no
///    root row to expand from and effectively disappears from the tree. A
///    real client never creates this (SpaceUseCase.addChild's own
///    `spaceId == childRoomId` guard prevents the direct case), so this
///    only matters for a malformed/adversarial hierarchy, not normal use.
///  - Still not built (split out as REQ-ROOM-043, not this pass): the rail
///    is only wired into `/bc/rooms`, `/bc/rooms/:roomid` and
///    `/bc/spaces/:spaceid` — settings/directory/media-library screens
///    still don't carry it.
// END_SPACES_SIDEBAR
import 'package:barechat/barechat/ui/widgets/burst_coalescer.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart' show BCPalette;
import 'dart:async';

import 'package:barechat/barechat/ui/room_location.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart'
    show aggregatedHasUnread, aggregatedNotificationCount;
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show SpacesSidebarIds, SpacesSidebarKeys;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// The hierarchy content itself: a scrollable tree of the user's top-level
/// joined spaces, each expandable in place to reveal its direct children.
class BCSpacesSidebar extends StatefulWidget {
  /// DI seam for tests (same shape as AdaptiveChatShell's own `sidebar`
  /// parameter and story_visibility_settings.dart's `viewerBackend`):
  /// defaults to the real backend-singleton-backed room list, which needs a
  /// live logged-in session a widget-test sandbox doesn't have.
  final List<BCRoom>? rooms;

  /// REQ-ROOM-036 DI seam: defaults to the real
  /// `BareChatBackend().getSpaceChildren` (the same
  /// `barechat_get_space_children` FFI call space_browser.dart already uses
  /// to read `via`/`suggested`/`order`), which needs a live logged-in
  /// session a widget-test sandbox doesn't have. Overriding it lets tests
  /// prove the admin-set `order` field actually reorders the tree without a
  /// real backend.
  final Future<List<BCSpaceChild>> Function(String spaceId)? childOrderFetcher;

  const BCSpacesSidebar({super.key, this.rooms, this.childOrderFetcher});

  @override
  State<BCSpacesSidebar> createState() => _BCSpacesSidebarState();
}

class _BCSpacesSidebarState extends State<BCSpacesSidebar> {
  final BareChatBackend _backend = BareChatBackend.screen();

  /// Which space ids are currently expanded — in-memory only for this
  /// widget's lifetime, matching space_browser.dart's own
  /// `_collapsedJoined`/`_collapsedUnjoined` (not persisted to AppState)
  /// rather than inventing a new persisted-setting shape for this v1.
  final Set<String> _expanded = {};

  /// REQ-ROOM-036: spaceId -> its children's room ids in admin-set
  /// `m.space.child` `order` (server-sorted per the Matrix spec by
  /// `barechat_get_space_children`'s own Rust-side sort — order string
  /// lexicographically, then room id as tiebreak), fetched lazily the
  /// first time a space is expanded. Empty/missing means "no fetch has
  /// completed yet for this space" — `_applyAdminOrder` then leaves
  /// [BCRoom.spaceChildren]'s own (arbitrary sync) order alone rather than
  /// blocking the tree from rendering on a slow/failed network call.
  final Map<String, List<String>> _orderedChildIds = {};
  final Set<String> _orderFetchInFlight = {};

  Future<List<BCSpaceChild>> Function(String) get _fetchOrder =>
      widget.childOrderFetcher ?? _backend.getSpaceChildren;

  /// Fires (at most once per space id, until it resolves) the same
  /// `getSpaceChildren`/`barechat_get_space_children` call
  /// space_browser.dart already makes, purely to learn the admin-set
  /// `order` — [BCRoom.spaceChildren] itself only ever carries plain ids,
  /// never `order` (see this file's own top-of-file doc comment on why
  /// that field stays a network round-trip rather than something synced
  /// locally). A failed/offline fetch is swallowed: the tree still renders,
  /// just in whatever order sync happened to return the ids.
  Future<void> _maybeFetchOrder(String spaceId) async {
    if (_orderedChildIds.containsKey(spaceId) ||
        _orderFetchInFlight.contains(spaceId))
      return;
    _orderFetchInFlight.add(spaceId);
    try {
      final children = await _fetchOrder(spaceId);
      if (!mounted) return;
      setState(
        () =>
            _orderedChildIds[spaceId] = children.map((c) => c.roomId).toList(),
      );
    } catch (_) {
      // Network/backend failure: silently keep the sync-order fallback —
      // see this method's own doc comment.
    } finally {
      _orderFetchInFlight.remove(spaceId);
    }
  }

  /// Reorders [children] in place to match [_orderedChildIds]'s admin-set
  /// order for [spaceId], when known. Any child NOT present in that order
  /// (e.g. the order fetch raced a very recently-added child, or simply
  /// hasn't resolved for this space at all) keeps its original relative
  /// position, appended after every child whose order IS known — so a
  /// partial/stale order list can only refine the sync order, never drop a
  /// real child from view.
  void _applyAdminOrder(String spaceId, List<BCRoom> children) {
    final order = _orderedChildIds[spaceId];
    if (order == null) return;
    // The order list already is the core's order: walk it, never re-sort.
    final byId = {for (final c in children) c.id: c};
    final known = <BCRoom>[];
    for (final id in order) {
      final c = byId.remove(id);
      if (c != null) known.add(c);
    }
    final unknown = [
      for (final c in children)
        if (byId.containsKey(c.id)) c,
    ];
    children
      ..clear()
      ..addAll(known)
      ..addAll(unknown);
  }

  // A burst of backend notifications rebuilds the tree once: each build asks
  // the core for the whole chat list state.
  late final _data = BurstCoalescer(() => setState(() {}));

  @override
  void initState() {
    super.initState();
    _backend.addListener(_onBackendChange);
  }

  @override
  void dispose() {
    _backend.removeListener(_onBackendChange);
    _data.cancel();
    super.dispose();
  }

  void _onBackendChange() {
    if (mounted) _data.signal();
  }

  List<BCRoom> get _rooms => widget.rooms ?? _backend.rooms;

  void _toggle(String id) {
    setState(() {
      if (_expanded.contains(id)) {
        _expanded.remove(id);
      } else {
        _expanded.add(id);
        // REQ-ROOM-036: kick off the admin-order fetch right as the
        // children it reorders become visible — fire-and-forget (it
        // `setState`s itself once it resolves), not awaited here so
        // expanding stays instant even on a slow connection.
        unawaited(_maybeFetchOrder(id));
      }
    });
  }

  void _open(BCRoom room) {
    // Mirrors chat_list.dart's own onChatTap exactly: a space pushes the
    // full-screen browser (space_browser.dart) for management/drilling, a
    // room replaces the current chat, same as tapping it anywhere else.
    if (room.isSpace) {
      context.push('/bc/spaces/${room.id}');
    } else {
      context.go(roomLocation(room.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rooms = _rooms;
    final byId = {for (final r in rooms) r.id: r};
    // Which spaces are top level and in what order is the core's decision.
    final topLevel = _backend.topLevelSpacesOf(rooms);

    // Self-contained Material ancestor: this widget can be placed directly
    // beside another route's own Scaffold (see BCSpacesRailShell) rather
    // than inside one of its own, so it can't rely on an ancestor Scaffold
    // supplying Material context for its InkWell/IconButton rows.
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
              child: Text(
                (maybeL10n(context)?.chatViewSpacesTooltip ?? 'Spaces'),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Expanded(
              child: topLevel.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        (maybeL10n(context)?.chatListNoSpacesYet ?? 'No spaces yet'),
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView(
                    addAutomaticKeepAlives: false,
                      key: const Key('spaces-sidebar-tree'),
                      children: [
                        for (final space in topLevel)
                          ..._buildNode(
                            space,
                            byId,
                            rooms,
                            depth: 0,
                            ancestry: const {},
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// Recursively renders [room] and (if expanded) its children.
  ///
  /// [ancestry] guards against a malformed/cyclical `m.space.child`
  /// hierarchy (space A lists B as a child, B lists A) the same way
  /// room_store.dart's `aggregatedNotificationCount`/`aggregatedHasUnread`
  /// already do for the exact same underlying data — without it, a cycle
  /// would recurse forever and crash the app rather than just rendering an
  /// odd (but harmless, each id shown once per branch) tree.
  List<Widget> _buildNode(
    BCRoom room,
    Map<String, BCRoom> byId,
    List<BCRoom> allRooms, {
    required int depth,
    required Set<String> ancestry,
  }) {
    if (ancestry.contains(room.id)) return const [];
    final nextAncestry = {...ancestry, room.id};
    final expanded = _expanded.contains(room.id);
    final children = room.spaceChildren
        .map((id) => byId[id])
        .whereType<BCRoom>()
        .toList();
    // REQ-ROOM-036: reorder to the admin-set `m.space.child` `order`, once
    // known — a no-op until `_maybeFetchOrder(room.id)` resolves.
    _applyAdminOrder(room.id, children);
    final hasChildren = children.isNotEmpty;
    // REQ-ROOM-007: a space's row shows the same aggregated-unread notion
    // as everywhere else in the app (chat_list.dart/space_browser.dart),
    // not just its own count — a message buried in a sub-room must still
    // surface as unread on the space row above it.
    final unreadCount = room.isSpace
        ? aggregatedNotificationCount(room, allRooms)
        : room.notificationCount;
    final hasUnread = room.isSpace
        ? aggregatedHasUnread(room, allRooms)
        : room.hasNewMessages;
    return [
      _SpaceTreeRow(
        key: SpacesSidebarKeys.row(room.id),
        room: room,
        depth: depth,
        expanded: expanded,
        hasChildren: hasChildren,
        unreadCount: unreadCount,
        hasUnread: hasUnread,
        onToggle: hasChildren ? () => _toggle(room.id) : null,
        onTap: () => _open(room),
        resolveMxc: _backend.resolveMxc,
      ),
      if (expanded)
        for (final child in children)
          ..._buildNode(
            child,
            byId,
            allRooms,
            depth: depth + 1,
            ancestry: nextAncestry,
          ),
    ];
  }
}

class _SpaceTreeRow extends StatelessWidget {
  final BCRoom room;
  final int depth;
  final bool expanded;
  final bool hasChildren;
  final int unreadCount;
  final bool hasUnread;
  final VoidCallback? onToggle;
  final VoidCallback onTap;
  final String Function(String) resolveMxc;

  const _SpaceTreeRow({
    super.key,
    required this.room,
    required this.depth,
    required this.expanded,
    required this.hasChildren,
    required this.unreadCount,
    required this.hasUnread,
    required this.onToggle,
    required this.onTap,
    required this.resolveMxc,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final displayName = room.displayName;
    final toggleTooltip = expanded
        ? (maybeL10n(context)?.spacesSidebarCollapse ?? 'Collapse')
        : (maybeL10n(context)?.spacesSidebarExpand ?? 'Expand');
    return Tooltip(
      message: room.isSpace
          ? (maybeL10n(context)?.spacesSidebarOpenSpace ?? 'Open this space')
          : (maybeL10n(context)?.openThisRoom ?? 'Open this room'),
      // A row with a toggle of its own: a merged node would keep one of the two
      // tap actions, so the row is a container and both stay nodes.
      child: withContainerSemanticsId(SpacesSidebarIds.row, InkWell(
        onTap: onTap,
        child: Padding(
          // Indents one level (16px) per depth, so a sub-space's children
          // visibly nest further than the sub-space itself.
          padding: EdgeInsets.fromLTRB(8 + depth * 16, 6, 8, 6),
          child: Row(
            children: [
              SizedBox(
                width: 22,
                height: 22,
                child: hasChildren
                    ? withSemanticsIdAndTooltip(
                        SpacesSidebarIds.toggle,
                        toggleTooltip,
                        IconButton(
                          key: SpacesSidebarKeys.toggle(room.id),
                          padding: EdgeInsets.zero,
                          iconSize: 16,
                          constraints: const BoxConstraints(
                            minWidth: 22,
                            minHeight: 22,
                          ),
                          tooltip: toggleTooltip,
                          icon: BCIcon(
                            expanded ? BCIcons.chevD : BCIcons.chevR,
                          ),
                          onPressed: onToggle,
                        ),
                      )
                    : null,
              ),
              const SizedBox(width: 4),
              BCAvatar(
                avatarUrl: room.avatarUrl,
                name: displayName,
                radius: 13,
                resolveMxc: resolveMxc,
              ),
              const SizedBox(width: 10),
              // The requirement this widget exists for (REQ-ROOM-020) is
              // specifically about the room name never being hidden behind
              // its avatar — this Expanded+maxLines/ellipsis combination
              // (avatar and name each in their own non-overlapping slot,
              // same layout idiom as chat_list_item.dart/space_browser.dart)
              // is the concrete guard against that regression here too.
              Expanded(
                child: Text(
                  displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: room.isSpace && hasUnread
                        ? FontWeight.w700
                        : (room.isSpace ? FontWeight.w600 : FontWeight.normal),
                  ),
                ),
              ),
              if (unreadCount > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Tooltip(
                    message: room.isSpace
                        ? (maybeL10n(context)?.chatListUnreadInSpaceTooltip ?? 'Includes unread messages from rooms in this space')
                        : (maybeL10n(context)?.chatListUnreadMessagesTooltip ?? 'Unread messages'),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        unreadCount > 99 ? '99+' : '$unreadCount',
                        style: TextStyle(
                          fontSize: 10,
                          color: theme.colorScheme.onPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      )),
    );
  }
}

/// Width/setting gate that places [BCSpacesSidebar] as a persistent rail to
/// the LEFT of [child] — REQ-ROOM-020's concrete fix for the audit's first
/// gap ("the space browser's own route ... is a separate top-level
/// MaterialPage, not nested inside AdaptiveChatShell, so no sidebar
/// accompanies sub-space browsing at all"): unlike AdaptiveChatShell (which
/// only ever wraps `/bc/rooms/:roomid`), routes.dart applies this shell to
/// every route that needs the space hierarchy visible alongside it:
/// `/bc/rooms`, `/bc/rooms/:roomid` (itself already wrapped in
/// AdaptiveChatShell — REQ-MISC-003's own room-list sidebar), and
/// `/bc/spaces/:spaceid` (space_browser.dart's full-screen drill page).
///
/// Same "settings-gated + width-gated" pattern AdaptiveChatShell already
/// established, but its own dedicated `spacesSidebar` setting rather than
/// overloading `roomListSidebar` — this is a materially different
/// navigation surface (a space/sub-space hierarchy, not a flat room list),
/// so the two are independently toggleable and don't have to agree.
///
/// Layout order intentionally mirrors the reference layout this
/// requirement itself names (Element's persistent space-icon rail): a
/// narrow space rail on the far edge of the screen, then whatever room-
/// list sidebar is active, then the chat/space content — i.e. this shell's
/// [rail] | AdaptiveChatShell's own [room list] | [chat].
///
/// [wideBreakpoint] is deliberately well above AdaptiveChatShell's own 840:
/// AdaptiveChatShell reads `MediaQuery.sizeOf(context).width` directly (the
/// *full* window, not the width actually left over once this shell's own
/// rail is subtracted) to decide its own sidebar width, so its computed
/// max sidebar width (hard-capped at `maxSidebarWidth` = 560 for any window
/// wide enough to reach that cap at all) must still fit inside the space
/// genuinely left over after this rail, or the chat pane it wraps could
/// render narrower than AdaptiveChatShell itself believes it guaranteed.
/// Worst case once nested: this shell can reserve at most `maxRailWidth`
/// (300) + `dividerWidth` (8, the drag hit-area — see REQ-ROOM-036 below)
/// = 308px; AdaptiveChatShell's own worst-case footprint is
/// `maxSidebarWidth` (560) + its own divider (8) + its own `minChatWidth`
/// (320) = 888px. Requiring `wideBreakpoint` >= 308 + 888 = 1196 guarantees
/// the real leftover width can never fall below AdaptiveChatShell's own
/// minimum — verified at 1210 (a little headroom) rather than the exact
/// boundary. This avoids overriding MediaQuery for [child] (which would
/// also affect every other width-sensitive descendant several layers down
/// — message bubbles, etc. — well beyond what this pass can safely verify)
/// while still being provably safe rather than a guessed constant.
///
/// REQ-ROOM-036: the rail is drag-resizable and collapsible, following
/// whatever AdaptiveChatShell/REQ-THEME-006 actually built for the
/// room-list sidebar (not a new "icons-only" convention this app has no
/// other instance of): the divider is itself a drag handle that live-
/// resizes [AppState]'s persisted `spacesSidebarWidth` setting (clamped to
/// [minRailWidth]/[maxRailWidth], the same bounds the generated Settings
/// page's slider for that key uses — requirements/settings.xml's
/// `spacesSidebarWidth` entry), and an in-context button next to the
/// divider "collapses" the rail by turning the `spacesSidebar` setting off
/// — exactly AdaptiveChatShell's own collapse button, which likewise fully
/// hides its sidebar (no icons-only mode exists there either) rather than
/// shrinking it to icons. [defaultRailWidth] (220) matches this shell's
/// previous fixed width exactly, so a user who never touches the new
/// resize handle sees no change at all.
class BCSpacesRailShell extends StatefulWidget {
  static const double wideBreakpoint = 1210;
  static const double defaultRailWidth = 220;
  static const double minRailWidth = 160;
  static const double maxRailWidth = 300;

  final Widget child;

  /// DI seam for tests, same shape as AdaptiveChatShell's own `sidebar`
  /// parameter.
  final Widget? rail;

  const BCSpacesRailShell({super.key, required this.child, this.rail});

  @override
  State<BCSpacesRailShell> createState() => _BCSpacesRailShellState();
}

class _BCSpacesRailShellState extends State<BCSpacesRailShell> {
  /// Width of the drag-handle column itself — matches AdaptiveChatShell's
  /// own `dividerWidth` (a 1px visual line inside an 8px-wide hit area; a
  /// literal 1px hit-area would be unusably precise for a real pointer/
  /// touch drag).
  static const double dividerWidth = 8;

  /// Live-dragged width, so the divider follows the pointer smoothly
  /// without round-tripping through SharedPreferences on every pixel of
  /// movement — only committed to AppState (see [_onDragEnd]) once the
  /// drag ends. Mirrors AdaptiveChatShell's own `_dragWidth`.
  double? _dragWidth;

  // AppState.doubleOf already falls back to kSettings' declared default
  // (220, requirements/settings.xml's `spacesSidebarWidth` entry) whenever
  // nothing has been persisted yet.
  double get _persistedWidth => AppState().doubleOf(SettingKeys.spacesSidebarWidth);

  void _onDragUpdate(DragUpdateDetails details) {
    final base = _dragWidth ?? _persistedWidth;
    final next = (base + details.delta.dx).clamp(
      BCSpacesRailShell.minRailWidth,
      BCSpacesRailShell.maxRailWidth,
    );
    setState(() => _dragWidth = next);
  }

  void _onDragEnd(DragEndDetails details) {
    final width = _dragWidth;
    if (width != null) AppState().setDouble(SettingKeys.spacesSidebarWidth, width);
  }

  @override
  Widget build(BuildContext context) =>
      BCOverlayAnchor(child: _buildShell(context));

  Widget _buildShell(BuildContext context) {
    final enabled = AppState().boolOf(SettingKeys.spacesSidebar);
    final wide =
        MediaQuery.sizeOf(context).width >= BCSpacesRailShell.wideBreakpoint;
    if (!enabled || !wide) return widget.child;
    final width = (_dragWidth ?? _persistedWidth).clamp(
      BCSpacesRailShell.minRailWidth,
      BCSpacesRailShell.maxRailWidth,
    );
    return Stack(
      children: [
        Row(
          children: [
            SizedBox(
              width: width,
              child: widget.rail ?? const BCSpacesSidebar(),
            ),
            MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              // Same deliberate omission as AdaptiveChatShell's own resize
              // handle (see its doc comment / REQ-THEME-019's audit entry): no
              // `onTap`, so nothing for keyboard Enter/Space to activate — the
              // in-context collapse button below is the keyboard-reachable way
              // to remove the rail entirely, so no keyboard user is stuck
              // unable to reach [child] because of this handle.
              child: withSemanticsId(SpacesSidebarIds.railResizeHandle, GestureDetector(
                key: SpacesSidebarKeys.railResizeHandle,
                behavior: HitTestBehavior.translucent,
                onHorizontalDragUpdate: _onDragUpdate,
                onHorizontalDragEnd: _onDragEnd,
                child: const SizedBox(
                  width: dividerWidth,
                  child: Center(child: VerticalDivider(width: 1)),
                ),
              )),
            ),
            Expanded(child: widget.child),
          ],
        ),
        // REQ-ROOM-036 (verify clause: "the sidebar can be resized or
        // collapsed to icons-only" — see this class's own doc comment for why
        // "collapsed to icons-only" specifically is not what this app's own
        // established pattern actually does): immediate in-context affordance
        // next to the divider, same placement/sizing as AdaptiveChatShell's.
        Positioned(
          top: 8,
          left: width - 4,
          child: Material(
            color: BCPalette.of(context).transparent,
            child: withSemanticsIdAndTooltip(SpacesSidebarIds.railCollapseButton, (maybeL10n(context)?.hideSpacesSidebarTooltip ?? 'Hide spaces sidebar'), IconButton(
              key: SpacesSidebarKeys.railCollapseButton,
              tooltip: (maybeL10n(context)?.hideSpacesSidebarTooltip ?? 'Hide spaces sidebar'),
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: const Icon(Icons.first_page_outlined, size: 18),
              onPressed: () {
                AppState().setBool(SettingKeys.spacesSidebar, false);
                // This widget doesn't listen to AppState notifications (it
                // only ever reads `boolOf` fresh inside `build`) — the
                // `setState` is what actually forces that re-read, exactly
                // as AdaptiveChatShell's own collapse button does.
                setState(() {});
              },
            )),
          ),
        ),
      ],
    );
  }
}
