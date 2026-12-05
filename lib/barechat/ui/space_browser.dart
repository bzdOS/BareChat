// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SPACE_BROWSER
/// purpose: Browse a space's real child hierarchy (`m.space.child`/`m.space.parent`
/// state events, via barechat_get_space_children etc — REQ-ROOM-002/004/007/
/// 008/009/013).
// END_SPACE_BROWSER
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/room_location.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'dart:convert';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart'
    show aggregatedHasUnread, aggregatedNotificationCount;
import 'package:barechat/barechat/domain/space_usecase.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/dialogs.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// How long the page waits on the network reads before it gives up and shows
/// an error with a retry button. Just above the core's own 60 s job bound.
const Duration spaceLoadTimeout = Duration(seconds: 65);

class BCSpaceBrowser extends StatefulWidget {
  final String spaceId;

  /// The bound on the network reads; see [spaceLoadTimeout].
  final Duration loadTimeout;
  const BCSpaceBrowser({
    super.key,
    required this.spaceId,
    this.loadTimeout = spaceLoadTimeout,
  });

  @override
  State<BCSpaceBrowser> createState() => _BCSpaceBrowserState();
}

class _BCSpaceBrowserState extends State<BCSpaceBrowser>
    with ErrorHandler<BCSpaceBrowser> {
  final BareChatBackend _backend = BareChatBackend();
  List<BCSpaceChild> _children = [];
  final Map<String, String> _roomNames = {};

  /// The server's hierarchy entries for this space's rooms (name, topic,
  /// member count of rooms the user has not joined, which the local store
  /// knows nothing about). Empty when the server call failed.
  final Map<String, BCHierarchyRoom> _hierarchy = {};
  bool _loading = true;
  String? _error;
  bool _collapsedJoined = false;
  bool _collapsedUnjoined = false;
  String _query = '';
  bool _canManage = false;

  @override
  void initState() {
    super.initState();
    _load();
    // REQ-ROOM-011: live updates — a room name/favourite/unread change made
    // elsewhere (or a hierarchy edit from this very page) shows up without
    // needing the manual refresh button.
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

  /// purpose: Load the space's children. The ids the local room list already
  ///   holds show at once; the network reads (children, room, hierarchy) then
  ///   replace them, bounded by [BCSpaceBrowser.loadTimeout]. A failure keeps
  ///   the local rows and shows the error row with retry above them.
  Future<void> _load() async {
    final local = _backend.rooms
        .where((r) => r.id == widget.spaceId)
        .firstOrNull;
    setState(() {
      _loading = true;
      _error = null;
      if (_children.isEmpty && local != null) {
        _children = [
          for (final id in local.spaceChildren) BCSpaceChild(roomId: id),
        ];
      }
    });
    try {
      var children = await _backend
          .getSpaceChildren(widget.spaceId)
          .timeout(widget.loadTimeout);
      final space = await _backend
          .getRoom(widget.spaceId)
          .timeout(widget.loadTimeout);
      // Best-effort: the server's view of the hierarchy lists children the
      // user has not joined together with their name, topic and member count.
      final hierarchy = <String, BCHierarchyRoom>{};
      try {
        final page = await _backend
            .getSpaceHierarchy(widget.spaceId)
            .timeout(widget.loadTimeout);
        for (final r in page.rooms) {
          hierarchy[r.roomId] = r;
        }
        final known = children.map((c) => c.roomId).toSet();
        final extra = hierarchy[widget.spaceId]?.children ?? const <String>[];
        children = [
          ...children,
          for (final id in extra)
            if (known.add(id))
              BCSpaceChild(roomId: id, via: hierarchy[id]?.via ?? const []),
        ];
      } catch (_) {
        // The old name lookup below still covers what it covered before.
      }
      final unjoined = children
          .map((c) => c.roomId)
          .where((id) => !_backend.rooms.any((r) => r.id == id))
          .toList();
      // Best-effort: resolve names for rooms we haven't joined (FC #1808).
      final names = <String, String>{};
      for (final id in unjoined.take(20)) {
        if (hierarchy[id]?.name?.isNotEmpty ?? false) continue;
        try {
          final name = await _backend
              .getStateEvent(id, 'm.room.name')
              .timeout(widget.loadTimeout);
          if (name != null && name.isNotEmpty) {
            String? decoded;
            try {
              final data = jsonDecode(name);
              decoded = data is Map ? data['name']?.toString() : name;
            } catch (_) {
              decoded = name;
            }
            if (decoded != null && decoded.isNotEmpty) names[id] = decoded;
          }
        } catch (_) {
          // Best-effort per-room name resolution (see the comment above this
          // loop) — this one room just keeps showing its raw room id instead
          // of a friendly name; nothing else on this screen depends on it.
        }
      }
      if (!mounted) return;
      setState(() {
        _children = children;
        _roomNames.addAll(names);
        _hierarchy
          ..clear()
          ..addAll(hierarchy);
        _canManage = SpaceUseCase.canManage(space);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  /// The name to show for a child the user has not joined: the server's
  /// hierarchy name, else the resolved state name, else the room id.
  String _unjoinedName(String id) {
    final h = _hierarchy[id]?.name;
    if (h != null && h.isNotEmpty) return h;
    return _roomNames[id] ?? id;
  }

  /// The row's second line: the topic and joined-member count the hierarchy
  /// gave, else [fallback].
  String _unjoinedSubtitle(String id, String fallback) {
    final h = _hierarchy[id];
    if (h == null) return fallback;
    final topic = (h.topic ?? '').trim();
    final members = '${h.numJoinedMembers}';
    return topic.isEmpty ? '$members · $fallback' : '$members · $topic';
  }

  /// The server names to join [id] through: the hierarchy entry's, else the
  /// `m.space.child` event's own.
  List<String> _viaFor(String id) {
    final fromHierarchy = _hierarchy[id]?.via ?? const <String>[];
    if (fromHierarchy.isNotEmpty) return fromHierarchy;
    for (final c in _children) {
      if (c.roomId == id) return c.via;
    }
    return const [];
  }

  Future<void> _joinAll() async {
    final l10n = L10n.of(context);
    final rooms = _backend.rooms;
    final unjoined = _children
        .map((c) => c.roomId)
        .where((id) => !rooms.any((r) => r.id == id))
        .toList();
    if (unjoined.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.allRoomsAlreadyJoined)));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.joiningRoomsProgress(unjoined.length))),
    );
    var failedCount = 0;
    for (final id in unjoined) {
      try {
        await _backend.joinRoom(id, via: _viaFor(id));
      } catch (e) {
        failedCount++;
        debugPrint('BCSpaceBrowser: joinAll failed to join room $id: $e');
      }
    }
    if (!mounted) return;
    // Previously this always said "Joined" even when some (or all) of the
    // joins above failed — the user had no way to tell a partial failure
    // from real success.
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          failedCount == 0
              ? l10n.joined
              : l10n.joinedSomeRoomsFailedMessage(
                  unjoined.length - failedCount,
                  unjoined.length,
                ),
        ),
      ),
    );
    _load();
  }

  /// REQ-ROOM-004: add an existing joined room as a child of this space.
  /// REQ-ROOM-001: the space itself is excluded from the picker (can't add a
  /// space as a child of itself) as an extra, immediate client-side guard on
  /// top of the authoritative one in barechat_add_space_child.
  Future<void> _addRoom() async {
    final l10n = L10n.of(context);
    final childIds = _children.map((c) => c.roomId).toSet();
    final candidates = _backend.rooms
        .where(
          (r) =>
              r.id != widget.spaceId &&
              !childIds.contains(r.id) &&
              r.membership == BCMembership.join,
        )
        .toList();
    if (candidates.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.noOtherRoomsAvailableToAdd)));
      return;
    }
    final picked = await showDialog<BCRoom>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(l10n.addToSpace),
        children: candidates
            .map(
              (r) => SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, r),
                child: Row(
                  children: [
                    BCAvatar(
                      avatarUrl: r.avatarUrl,
                      name: r.name,
                      radius: 14,
                      resolveMxc: _backend.resolveMxc,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        r.displayName,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (r.isSpace)
                      Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: Text(
                          l10n.space,
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                  ],
                ),
              ),
            )
            .toList(),
      ),
    );
    if (picked == null) return;
    try {
      await _backend.addSpaceChild(widget.spaceId, picked.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.addedToSpace(picked.displayName))),
      );
      _load();
    } catch (e) {
      if (mounted) showError(e);
    }
  }

  /// REQ-ROOM-002: create a new sub-space and immediately nest it under
  /// this one.
  Future<void> _createSubSpace() async {
    final result =
        await showDialog<({String name, String topic, List<String> invites})>(
          context: context,
          builder: (ctx) => const BCCreateSpaceDialog(),
        );
    if (result == null) return;
    try {
      final subSpaceId = await _backend.createSpace(
        name: result.name,
        topic: result.topic.isNotEmpty ? result.topic : null,
        inviteUserIds: result.invites.isNotEmpty ? result.invites : null,
      );
      if (subSpaceId == null) return;
      await _backend.addSpaceChild(widget.spaceId, subSpaceId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).subSpaceCreated(result.name))),
      );
      _load();
    } catch (e) {
      if (mounted) showError(e);
    }
  }

  /// REQ-ROOM-009: create a brand-new room directly inside this space —
  /// the concrete "create rooms within a space" action non-admins/mods are
  /// gated away from (only offered when [_canManage] is true; the AppBar
  /// button itself is hidden otherwise, and the Rust side will reject the
  /// state-event write with a permission error regardless).
  Future<void> _createRoomInSpace() async {
    final result =
        await showDialog<
          ({String name, String topic, List<String> invites, bool encrypt})
        >(
          context: context,
          builder: (ctx) => BCCreateRoomDialog(
            initialEncrypt: AppState().boolOf(
              SettingKeys.encryptNewRoomsByDefault,
            ),
          ),
        );
    if (result == null) return;
    try {
      final roomId = await _backend.createRoom(
        name: result.name,
        topic: result.topic.isNotEmpty ? result.topic : null,
        inviteUserIds: result.invites.isNotEmpty ? result.invites : null,
        encrypt: result.encrypt,
      );
      if (roomId == null) return;
      await _backend.addSpaceChild(widget.spaceId, roomId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(L10n.of(context).roomCreatedInSpace(result.name)),
        ),
      );
      _load();
    } catch (e) {
      if (mounted) showError(e);
    }
  }

  /// REQ-ROOM-004: remove a room from the space (the room itself is
  /// untouched, only the hierarchy relation).
  Future<void> _removeChild(BCSpaceChild child, String? name) async {
    final l10n = L10n.of(context);
    final confirmed = await confirmDialog(
      context,
      title: l10n.removeFromSpaceQuestion,
      message: l10n.removeFromSpaceConfirmMessage(name ?? child.roomId),
      confirmLabel: l10n.remove,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    try {
      await _backend.removeSpaceChild(widget.spaceId, child.roomId);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.removedFromSpace)));
      _load();
    } catch (e) {
      if (mounted) showError(e);
    }
  }

  /// REQ-ROOM-013: toggle whether a room is "suggested" within the space.
  Future<void> _toggleSuggested(BCSpaceChild child) async {
    try {
      await _backend.addSpaceChild(
        widget.spaceId,
        child.roomId,
        suggested: !child.suggested,
        order: child.order,
      );
      _load();
    } catch (e) {
      if (mounted) showError(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final rooms = _backend.rooms;
    final query = _query.trim().toLowerCase();
    final childById = {for (final c in _children) c.roomId: c};
    final joinedChildren =
        rooms.where((r) => childById.containsKey(r.id)).where((r) {
          if (query.isEmpty) return true;
          final name = r.displayName.toLowerCase();
          return name.contains(query) || r.id.toLowerCase().contains(query);
        }).toList()..sort((a, b) {
          // Suggested rooms first, then by the m.space.child `order` field.
          final aSug = childById[a.id]!.suggested ? 0 : 1;
          final bSug = childById[b.id]!.suggested ? 0 : 1;
          if (aSug != bSug) return aSug - bSug;
          final ao = childById[a.id]!.order;
          final bo = childById[b.id]!.order;
          if (ao != null && bo != null) return ao.compareTo(bo);
          if (ao != null) return -1;
          if (bo != null) return 1;
          return 0;
        });
    final unjoined = _children
        .map((c) => c.roomId)
        .where((id) => !rooms.any((r) => r.id == id))
        .where((id) {
          if (query.isEmpty) return true;
          return _unjoinedName(id).toLowerCase().contains(query);
        })
        .toList();
    final noMatch =
        query.isNotEmpty && joinedChildren.isEmpty && unjoined.isEmpty;

    final spaceRoom = rooms.where((r) => r.id == widget.spaceId).firstOrNull;
    final unreadTotal = spaceRoom != null
        ? aggregatedNotificationCount(spaceRoom, rooms)
        : 0;
    final hasUnread =
        spaceRoom != null && aggregatedHasUnread(spaceRoom, rooms);

    // REQ-ROOM-011: the space's own name is the primary title line (with an
    // overflow guard, since a long space name must never distort the
    // AppBar), and "Space contents (N/M rooms)" moves to a secondary line
    // rather than replacing the name entirely — previously this screen never
    // rendered the space's name as visible text anywhere, only as a single
    // avatar initial.
    final titleText = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          // REQ-ROOM-042: every surface shows the shared displayName —
          // the raw `name` can be the backend's "Empty Room" placeholder
          // even for a space that is not empty.
          spaceRoom?.displayName ?? widget.spaceId,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleMedium,
        ),
        Text(
          _children.isEmpty
              ? l10n.spaceContents
              : l10n.spaceContentsCount(
                  joinedChildren.length,
                  _children.length,
                ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w400,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );

    return Scaffold(
      appBar: AppBar(
        title: Semantics(
          header: true,
          child: Row(
            children: [
              Tooltip(
                message: l10n.spaceAvatarTooltip,
                child: BCAvatar(
                  avatarUrl: spaceRoom?.avatarUrl,
                  name: spaceRoom?.name,
                  radius: 14,
                  resolveMxc: _backend.resolveMxc,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(child: titleText),
              // REQ-ROOM-007: the space's aggregated unread count, visible from
              // inside its own browser too (not just the chat list row).
              if (unreadTotal > 0 || hasUnread) ...[
                const SizedBox(width: 8),
                Tooltip(
                  message: l10n.unreadMessagesInSpaceTooltip,
                  child: Badge(
                    label: unreadTotal > 0 ? Text('$unreadTotal') : null,
                    isLabelVisible: unreadTotal > 0,
                    child: const Icon(Icons.mark_email_unread, size: 16),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          if (_canManage) ...[
            IconButton(
              icon: const Icon(Icons.add_box_outlined),
              tooltip: l10n.addRoomToSpaceTooltip,
              onPressed: _addRoom,
            ),
            IconButton(
              icon: const Icon(Icons.add_circle_outline),
              tooltip: l10n.createNewRoomInSpaceTooltip,
              onPressed: _createRoomInSpace,
            ),
            IconButton(
              icon: const Icon(Icons.workspaces_outlined),
              tooltip: l10n.createSubSpaceTooltip,
              onPressed: _createSubSpace,
            ),
          ],
          IconButton(
            icon: const Icon(Icons.playlist_add_check),
            tooltip: l10n.joinAllTooltip,
            onPressed: _joinAll,
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: l10n.reloadSpaceRoomsTooltip,
            onPressed: _load,
          ),
        ],
      ),
      body: Column(
        children: [
          if (_loading) const LinearProgressIndicator(),
          if (!_canManage && !_loading && _error == null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  l10n.onlyModsCanManageSpaceRooms,
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          if (_error != null && _children.isNotEmpty)
            Container(
              key: const ValueKey('space-load-error'),
              width: double.infinity,
              color: theme.colorScheme.errorContainer,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.errorWithMessage(_error!),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                  TextButton(onPressed: _load, child: Text(l10n.retry)),
                ],
              ),
            ),
          if ((!_loading && _error == null) || _children.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: TextField(
                onChanged: (value) => setState(() => _query = value),
                decoration: InputDecoration(
                  hintText: l10n.filterRoomsHint,
                  prefixIcon: const Icon(Icons.search),
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
          Expanded(
            child: (_loading && _children.isEmpty)
                ? const Center(child: CircularProgressIndicator())
                : (_error != null && _children.isEmpty)
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          l10n.errorWithMessage(_error!),
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.tonal(
                          onPressed: _load,
                          child: Text(l10n.retry),
                        ),
                      ],
                    ),
                  )
                : _children.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.folder_open, size: 48),
                        const SizedBox(height: 12),
                        Text(
                          l10n.spaceIsEmpty,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(l10n.addRoomsToSpaceToSeeThemHere),
                        if (_canManage) ...[
                          const SizedBox(height: 16),
                          FilledButton.tonal(
                            onPressed: _addRoom,
                            child: Text(l10n.addARoom),
                          ),
                        ],
                      ],
                    ),
                  )
                : noMatch
                ? Center(child: Text(l10n.noRoomsMatch))
                : ListView(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                        child: Text(
                          l10n.roomsInThisSpace,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (joinedChildren.isNotEmpty) ...[
                        InkWell(
                          onTap: () => setState(
                            () => _collapsedJoined = !_collapsedJoined,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                            child: Row(
                              children: [
                                Icon(
                                  _collapsedJoined
                                      ? Icons.expand_more
                                      : Icons.expand_less,
                                  size: 16,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  l10n.joined,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (!_collapsedJoined)
                          ...joinedChildren.map((r) {
                            final child = childById[r.id]!;
                            final restricted =
                                r.joinRule == 'restricted' ||
                                r.joinRule == 'knock_restricted';
                            final childUnread = r.isSpace
                                ? aggregatedNotificationCount(r, rooms)
                                : r.notificationCount;
                            return Tooltip(
                              message: r.isSpace
                                  ? l10n.openThisSubSpace
                                  : l10n.openThisRoom,
                              child: ListTile(
                                leading: BCAvatar(
                                  avatarUrl: r.avatarUrl,
                                  name: r.name,
                                  resolveMxc: _backend.resolveMxc,
                                ),
                                title: Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        r.displayName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    if (child.suggested) ...[
                                      const SizedBox(width: 6),
                                      Tooltip(
                                        message: l10n.suggestedByAdminTooltip,
                                        child: Icon(
                                          Icons.star,
                                          size: 14,
                                          color: BCPalette.of(context).amberHi,
                                        ),
                                      ),
                                    ],
                                    if (restricted) ...[
                                      const SizedBox(width: 6),
                                      Tooltip(
                                        message:
                                            l10n.requiresSpaceMembershipTooltip,
                                        child: Icon(
                                          Icons.shield_outlined,
                                          size: 14,
                                          color: theme
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                subtitle: Row(
                                  children: [
                                    if (r.isSpace)
                                      Text(l10n.space)
                                    else
                                      const SizedBox.shrink(),
                                    if (childUnread > 0)
                                      Padding(
                                        padding: const EdgeInsets.only(left: 6),
                                        child: Text(
                                          l10n.unreadCountLabel(childUnread),
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (_canManage) ...[
                                      Tooltip(
                                        message: child.suggested
                                            ? l10n.unsuggestTooltip
                                            : l10n.markAsSuggestedTooltip,
                                        child: IconButton(
                                          icon: Icon(
                                            child.suggested
                                                ? Icons.star
                                                : Icons.star_border,
                                            size: 18,
                                          ),
                                          onPressed: () =>
                                              _toggleSuggested(child),
                                        ),
                                      ),
                                      Tooltip(
                                        message: l10n.removeFromSpace,
                                        child: IconButton(
                                          icon: const Icon(
                                            Icons.remove_circle_outline,
                                            size: 18,
                                          ),
                                          onPressed: () => _removeChild(
                                            child,
                                            r.trustedName,
                                          ),
                                        ),
                                      ),
                                    ],
                                    const Icon(Icons.chevron_right),
                                  ],
                                ),
                                onTap: () => r.isSpace
                                    ? context.push('/bc/spaces/${r.id}')
                                    : context.go(
                                        roomLocation(r.id),
                                      ),
                              ),
                            );
                          }),
                      ],
                      if (unjoined.isNotEmpty) ...[
                        InkWell(
                          onTap: () => setState(
                            () => _collapsedUnjoined = !_collapsedUnjoined,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                            child: Row(
                              children: [
                                Icon(
                                  _collapsedUnjoined
                                      ? Icons.expand_more
                                      : Icons.expand_less,
                                  size: 16,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  l10n.notJoined,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (!_collapsedUnjoined)
                          ...unjoined.map((id) {
                            final child = childById[id]!;
                            return ListTile(
                              leading: const CircleAvatar(
                                child: Icon(Icons.lock_outline, size: 18),
                              ),
                              title: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      _unjoinedName(id),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (child.suggested) ...[
                                    const SizedBox(width: 6),
                                    Tooltip(
                                      message: l10n.suggestedByAdminTooltip,
                                      child: Icon(
                                        Icons.star,
                                        size: 14,
                                        color: BCPalette.of(context).amberHi,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              subtitle: Text(
                                _unjoinedSubtitle(id, l10n.joinToChat),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (_canManage)
                                    Tooltip(
                                      message: l10n.removeFromSpace,
                                      child: IconButton(
                                        icon: const Icon(
                                          Icons.remove_circle_outline,
                                          size: 18,
                                        ),
                                        onPressed: () =>
                                            _removeChild(child, _unjoinedName(id)),
                                      ),
                                    ),
                                  IconButton(
                                    icon: const Icon(Icons.add_circle_outline),
                                    tooltip: l10n.join,
                                    onPressed: () async {
                                      try {
                                        await _backend.joinRoom(
                                          id,
                                          via: _viaFor(id),
                                        );
                                        if (mounted) {
                                          ScaffoldMessenger.of(
                                            this.context,
                                          ).showSnackBar(
                                            SnackBar(
                                              content: Text(l10n.joined),
                                            ),
                                          );
                                          _load();
                                        }
                                      } catch (e) {
                                        if (mounted) {
                                          ScaffoldMessenger.of(
                                            this.context,
                                          ).showSnackBar(
                                            SnackBar(
                                              content: Text(
                                                l10n.joinFailedMessage(
                                                  e.toString(),
                                                ),
                                              ),
                                            ),
                                          );
                                        }
                                      }
                                    },
                                  ),
                                ],
                              ),
                            );
                          }),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
