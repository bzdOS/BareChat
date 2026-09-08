// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SPACES_SIDEBAR
/// REQ-ROOM-020: a persistent, always-visible sidebar showing the user's
/// spaces AND their sub-spaces as a scrollable hierarchy — the concrete
/// surface this requirement's `<verify>` clause names ("scroll through a
/// spaces sidebar containing sub-spaces") and that neither the "Spaces"
/// filter chip inside the flat chat list (chat_list.dart) nor the
/// full-screen lib/barechat/ui/space_browser.dart (a push-navigation drill,
/// one space at a time) actually provide — see this requirement's audit
/// entry (requirements/audit/spaces_rooms.xml) for the exact gap this fills.
///
/// v1 scope, stated honestly (see this requirement's audit entry for the
/// full account of what's still missing):
///  - Shows top-level joined spaces (a space not itself listed as a child
///    of any other joined space — room_store.dart's `spaceChildRoomIds`,
///    reused rather than re-deriving the same relation a second way) as
///    the sidebar's root entries.
///  - Each space can be expanded in place to reveal its direct children —
///    both sub-spaces (further expandable, recursively) and sub-rooms —
///    entirely from [BCRoom.spaceChildren], which is already synced
///    locally on every space room (native/barechat_core/src/lib.rs's
///    `room_to_json` populates it for every synced space), so this needs
///    no new FFI call and updates live via BareChatBackend's existing
///    change notifications, same as the rest of the chat list.
///  - Depth is not capped in code (the recursion just keeps going, guarded
///    against cycles below), but this pass only exercises/verifies it to 2
///    levels deep (space -> sub-space -> its own children) — deeper
///    nesting should work by the same recursion but hasn't been tested
///    against a real multi-level hierarchy beyond that.
///  - Does NOT read the `m.space.child` `via`/`suggested`/`order` fields
///    (that still requires the async `barechat_get_space_children` call
///    space_browser.dart makes) — children list in whatever order
///    [BCRoom.spaceChildren] returns them, unordered relative to any
///    `order` field a space admin set.
///  - No drag-resize and no collapse-to-icons-only exists yet (unlike the
///    room-list sidebar's own REQ-THEME-006) — this is a fixed-width rail
///    for this first pass.
///  - Known edge case: [spaceChildRoomIds] (reused as-is, not forked) treats
///    any space appearing in its own `spaceChildren` — directly (a
///    self-loop) or via a closed cycle with no other top-level entry point
///    — as "already has a dedicated entry point elsewhere", so it has no
///    root row to expand from and effectively disappears from the tree. A
///    real client never creates this (SpaceUseCase.addChild's own
///    `spaceId == childRoomId` guard prevents the direct case), so this
///    only matters for a malformed/adversarial hierarchy, not normal use.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart'
    show aggregatedHasUnread, aggregatedNotificationCount, spaceChildRoomIds;
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// The hierarchy content itself: a scrollable tree of the user's top-level
/// joined spaces, each expandable in place to reveal its direct children.
class BCSpacesSidebar extends StatefulWidget {
  /// DI seam for tests (same shape as AdaptiveChatShell's own `sidebar`
  /// parameter and story_visibility_settings.dart's `viewerBackend`):
  /// defaults to the real backend-singleton-backed room list, which needs a
  /// live logged-in session a widget-test sandbox doesn't have.
  final List<BCRoom>? rooms;

  const BCSpacesSidebar({super.key, this.rooms});

  @override
  State<BCSpacesSidebar> createState() => _BCSpacesSidebarState();
}

class _BCSpacesSidebarState extends State<BCSpacesSidebar> {
  final BareChatBackend _backend = BareChatBackend();

  /// Which space ids are currently expanded — in-memory only for this
  /// widget's lifetime, matching space_browser.dart's own
  /// `_collapsedJoined`/`_collapsedUnjoined` (not persisted to AppState)
  /// rather than inventing a new persisted-setting shape for this v1.
  final Set<String> _expanded = {};

  @override
  void initState() {
    super.initState();
    _backend.addListener(_onBackendChange);
  }

  @override
  void dispose() {
    _backend.removeListener(_onBackendChange);
    super.dispose();
  }

  void _onBackendChange() {
    if (mounted) setState(() {});
  }

  List<BCRoom> get _rooms => widget.rooms ?? _backend.rooms;

  void _toggle(String id) {
    setState(() {
      if (_expanded.contains(id)) {
        _expanded.remove(id);
      } else {
        _expanded.add(id);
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
      context.go('/bc/rooms/${room.id}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rooms = _rooms;
    final byId = {for (final r in rooms) r.id: r};
    final childIds = spaceChildRoomIds(rooms);
    final topLevel = rooms.where((r) => r.isSpace && !childIds.contains(r.id)).toList()
      ..sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));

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
                'Spaces',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
            Expanded(
              child: topLevel.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        'No spaces yet',
                        style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurfaceVariant),
                      ),
                    )
                  : ListView(
                      key: const Key('spaces-sidebar-tree'),
                      children: [
                        for (final space in topLevel)
                          ..._buildNode(space, byId, rooms, depth: 0, ancestry: const {}),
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
    final children = room.spaceChildren.map((id) => byId[id]).whereType<BCRoom>().toList();
    final hasChildren = children.isNotEmpty;
    // REQ-ROOM-007: a space's row shows the same aggregated-unread notion
    // as everywhere else in the app (chat_list.dart/space_browser.dart),
    // not just its own count — a message buried in a sub-room must still
    // surface as unread on the space row above it.
    final unreadCount = room.isSpace ? aggregatedNotificationCount(room, allRooms) : room.notificationCount;
    final hasUnread = room.isSpace ? aggregatedHasUnread(room, allRooms) : room.hasNewMessages;
    return [
      _SpaceTreeRow(
        key: ValueKey('spaces-sidebar-row-${room.id}'),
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
          ..._buildNode(child, byId, allRooms, depth: depth + 1, ancestry: nextAncestry),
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
    return Tooltip(
      message: room.isSpace ? 'Open this space' : 'Open this room',
      child: InkWell(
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
                    ? IconButton(
                        key: ValueKey('spaces-sidebar-toggle-${room.id}'),
                        padding: EdgeInsets.zero,
                        iconSize: 16,
                        constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
                        tooltip: expanded ? 'Collapse' : 'Expand',
                        icon: Icon(expanded ? Icons.expand_more : Icons.chevron_right),
                        onPressed: onToggle,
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
                    fontWeight: room.isSpace && hasUnread ? FontWeight.w700 : (room.isSpace ? FontWeight.w600 : FontWeight.normal),
                  ),
                ),
              ),
              if (unreadCount > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Tooltip(
                    message: room.isSpace ? 'Includes unread messages from rooms in this space' : 'Unread messages',
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        unreadCount > 99 ? '99+' : '$unreadCount',
                        style: TextStyle(fontSize: 10, color: theme.colorScheme.onPrimary),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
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
/// Worst case once nested: this shell reserves `railWidth` (220) +
/// `dividerWidth` (1) = 221px; AdaptiveChatShell's own worst-case footprint
/// is `maxSidebarWidth` (560) + its own divider (8) + its own
/// `minChatWidth` (320) = 888px. Requiring `wideBreakpoint` >= 221 + 888 =
/// 1109 guarantees the real leftover width can never fall below
/// AdaptiveChatShell's own minimum — verified at 1120 (a little headroom)
/// rather than the exact boundary. This avoids overriding MediaQuery for
/// [child] (which would also affect every other width-sensitive descendant
/// several layers down — message bubbles, etc. — well beyond what this
/// pass can safely verify) while still being provably safe rather than a
/// guessed constant.
class BCSpacesRailShell extends StatelessWidget {
  static const double wideBreakpoint = 1120;
  static const double railWidth = 220;
  static const double dividerWidth = 1;

  final Widget child;

  /// DI seam for tests, same shape as AdaptiveChatShell's own `sidebar`
  /// parameter.
  final Widget? rail;

  const BCSpacesRailShell({super.key, required this.child, this.rail});

  @override
  Widget build(BuildContext context) {
    final enabled = AppState().boolOf('spacesSidebar');
    final wide = MediaQuery.sizeOf(context).width >= wideBreakpoint;
    if (!enabled || !wide) return child;
    return Row(
      children: [
        SizedBox(width: railWidth, child: rail ?? const BCSpacesSidebar()),
        const VerticalDivider(width: dividerWidth, thickness: dividerWidth),
        Expanded(child: child),
      ],
    );
  }
}
