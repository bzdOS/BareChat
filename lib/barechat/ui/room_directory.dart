// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_ROOM_DIRECTORY
/// purpose: Public room directory (GET /_matrix/client/v3/publicRooms).
// END_ROOM_DIRECTORY
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/ui/room_location.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;

class BCRoomDirectory extends StatefulWidget {
  const BCRoomDirectory({super.key});

  @override
  State<BCRoomDirectory> createState() => _BCRoomDirectoryState();
}

/// A non-200 answer from the public room directory endpoint.
class _DirectoryHttpError implements Exception {
  _DirectoryHttpError(this.statusCode);
  final int statusCode;
}

String _errorText(L10n l10n, Object error) {
  if (error is _DirectoryHttpError) {
    return error.statusCode == 404
        ? l10n.roomDirectoryNotOffered
        : l10n.roomDirectoryServerError(error.statusCode);
  }
  return l10n.roomDirectoryLoadFailed;
}

class _BCRoomDirectoryState extends State<BCRoomDirectory> {
  final BareChatBackend _backend = BareChatBackend();
  final ScrollController _scrollController =
      ScrollController(); // FC #1938: room directory pagination
  List<Map<String, dynamic>> _rooms = [];
  bool _loading = true;
  bool _loadingMore = false;
  Object? _error;
  String _query = '';
  String _server = '';
  String? _nextBatch;
  bool _hideJoined = false;
  String? _joiningRoomId;
  Timer? _debounce;
  DateTime? _lastUpdated;
  final TextEditingController _queryController = TextEditingController();
  final FocusNode _queryFocusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _queryFocusNode.requestFocus();
    });
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _queryController.dispose();
    _queryFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(L10n.of(context).roomDirectoryRefreshed)),
      );
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      _loadMore();
    }
  }

  String _serverValue(String v) {
    final s = v.trim();
    if (s.isEmpty) return s;
    if (s.startsWith('http://') || s.startsWith('https://')) return s;
    return 'https://$s/';
  }

  int get _joinedInResults => _rooms
      .where(
        (r) => _backend.rooms.any(
          (joined) =>
              joined.id == r['room_id'].toString() &&
              joined.membership == BCMembership.join,
        ),
      )
      .length;

  Map<String, dynamic> _body({String? since}) {
    final q = _query.trim();
    final body = q.isEmpty
        ? {'limit': 50}
        : {
            'limit': 50,
            'filter': {'generic_search_term': q},
          };
    final server = _serverValue(_server);
    if (server.isNotEmpty) body['server'] = server;
    if (since != null) body['since'] = since;
    return body;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _nextBatch = null;
    });
    try {
      final token = await _backend.getAccessToken();
      final hs = _backend.homeserver ?? 'https://matrix.org';
      final url =
          '${hs.replaceAll(RegExp(r'/$'), '')}/_matrix/client/v3/publicRooms';
      final resp = await http.post(
        Uri.parse(url),
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
        },
        body: jsonEncode(_body()),
      );
      if (resp.statusCode != 200) throw _DirectoryHttpError(resp.statusCode);
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _rooms = (data['chunk'] as List? ?? []).cast<Map<String, dynamic>>();
        _loading = false;
        _nextBatch = data['next_batch'] as String?;
        _lastUpdated = DateTime.now();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  // FC #1938: fetch the next page of the current directory query and append it.
  String _twoDigits(int n) => n.toString().padLeft(2, '0');

  Future<void> _loadMore() async {
    if (_nextBatch == null || _loadingMore || _loading) return;
    setState(() {
      _loadingMore = true;
    });
    try {
      final token = await _backend.getAccessToken();
      final hs = _backend.homeserver ?? 'https://matrix.org';
      final url =
          '${hs.replaceAll(RegExp(r'/$'), '')}/_matrix/client/v3/publicRooms';
      final resp = await http.post(
        Uri.parse(url),
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
        },
        body: jsonEncode(_body(since: _nextBatch)),
      );
      if (resp.statusCode != 200) throw _DirectoryHttpError(resp.statusCode);
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      if (!mounted) return;
      final chunk = (data['chunk'] as List? ?? []).cast<Map<String, dynamic>>();
      final seen = _rooms.map((r) => r['room_id']).toSet();
      setState(() {
        _rooms = [
          ..._rooms,
          ...chunk.where((r) => !seen.contains(r['room_id'])),
        ];
        _loadingMore = false;
        _nextBatch = data['next_batch'] as String?;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingMore = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Semantics(
          header: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l10n.roomDirectoryTitle(_rooms.length)),
              Tooltip(
                message: l10n.roomDirectoryTitleTooltip,
                child: Text(
                  l10n.roomDirectorySubtitle(_rooms.length),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: l10n.roomDirectoryReloadTooltip,
            onPressed: _refresh,
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                l10n.roomDirectoryIntro,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              children: [
                Tooltip(
                  message: l10n.roomDirectorySearchTooltip,
                  child: TextField(
                    controller: _queryController,
                    focusNode: _queryFocusNode,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: l10n.shareTargetSearchRoomsHint,
                      prefixIcon: const Icon(Icons.search, size: 20),
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                      suffixIcon: _query.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 20),
                              tooltip: l10n.clearSearch,
                              onPressed: () {
                                _queryController.clear();
                                _debounce?.cancel();
                                _query = '';
                                setState(() {});
                                _load();
                              },
                            )
                          : null,
                    ),
                    onSubmitted: (_) {
                      _debounce?.cancel();
                      _load();
                    },
                    onChanged: (v) {
                      _query = v;
                      _debounce?.cancel();
                      _debounce = Timer(
                        const Duration(milliseconds: 400),
                        _load,
                      );
                    },
                  ),
                ),
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    l10n.roomDirectorySearchHelp,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    l10n.roomDirectorySearchTip,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Tooltip(
                    message: l10n.roomDirectoryHideJoinedTooltip,
                    child: FilterChip(
                      label: Text(l10n.roomDirectoryShowOnlyNew),
                      selected: _hideJoined,
                      onSelected: (v) => setState(() => _hideJoined = v),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  decoration: InputDecoration(
                    hintText: l10n.roomDirectoryServerHint,
                    prefixIcon: const Icon(Icons.dns, size: 20),
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(20),
                    ),
                  ),
                  onSubmitted: (_) => _load(),
                  onChanged: (v) {
                    _server = v;
                    _load();
                  },
                ),
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    l10n.roomDirectoryServerHelp,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (_lastUpdated != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Tooltip(
                        message: l10n.roomDirectoryLastUpdatedTooltip,
                        child: Text(
                          l10n.roomDirectoryUpdatedAt(
                            _twoDigits(_lastUpdated!.hour),
                            _twoDigits(_lastUpdated!.minute),
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: Column(
              children: [
                if (_loading && _query.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      l10n.roomDirectorySearching,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                if (_rooms.isNotEmpty && !_loading && _error == null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8, left: 16, right: 16),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Tooltip(
                            message: l10n.roomDirectoryMatchingTooltip,
                            child: Text(
                              l10n.roomDirectoryRoomsFound(_rooms.length),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          if (_joinedInResults > 0) ...[
                            const SizedBox(height: 2),
                            Text(
                              l10n.roomDirectoryJoinedCount(_joinedInResults),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                          const SizedBox(height: 2),
                          Text(
                            l10n.roomDirectoryPublicNote,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            l10n.roomDirectoryTapNote,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            l10n.roomDirectoryJoinedMarkNote,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            l10n.roomDirectoryScrollNote,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : _error != null
                      ? Center(
                          child: Text(
                            _errorText(l10n, _error!),
                            style: TextStyle(color: theme.colorScheme.error),
                          ),
                        )
                      : _query.trim().isEmpty && _rooms.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                l10n.roomDirectorySearchPrompt,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                l10n.roomDirectoryBrowseNote,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        )
                      : _query.trim().isNotEmpty && _rooms.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.search_off,
                                size: 40,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                l10n.roomDirectoryNoResultsFor(_query.trim()),
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        )
                      : _buildRoomsList(),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                l10n.roomDirectoryFooterPublic,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 12,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                l10n.roomDirectoryFooterJoinFew,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 12,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                l10n.roomDirectoryFooterJoinRequest,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 12,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRoomsList() {
    final visibleRooms = _hideJoined
        ? _rooms
              .where(
                (r) => !_backend.rooms.any(
                  (joined) => joined.id == r['room_id'].toString(),
                ),
              )
              .toList()
        : _rooms;
    if (visibleRooms.isEmpty) {
      final allJoined =
          _rooms.isNotEmpty &&
          _rooms.every(
            (r) => _backend.rooms.any(
              (joined) => joined.id == r['room_id'].toString(),
            ),
          );
      final l10n = L10n.of(context);
      return Center(
        child: Text(
          allJoined ? l10n.roomDirectoryAllJoined : l10n.roomDirectoryNoneFound,
        ),
      );
    }
    return ListView.builder(
      controller: _scrollController,
      itemCount:
          visibleRooms.length +
          (_loadingMore ? 1 : 0) +
          (_nextBatch != null && !_loadingMore ? 2 : 1),
      itemBuilder: (ctx, i) {
        final l10n = L10n.of(ctx);
        if (i < visibleRooms.length) {
          final room = visibleRooms[i];
          final name =
              room['name']?.toString() ??
              room['room_id']?.toString() ??
              l10n.roomDirectoryFallbackName;
          final topic = room['topic']?.toString() ?? '';
          final memberCountRaw = room['num_joined_members'];
          final memberCount = memberCountRaw is int
              ? memberCountRaw
              : int.tryParse(memberCountRaw?.toString() ?? '');
          final memberCountLabel = memberCount?.toString() ?? '?';
          final roomId = room['room_id'].toString();
          final alreadyJoined = _backend.rooms.any(
            (r) => r.id == roomId && r.membership == BCMembership.join,
          );
          final encrypted =
              room['is_encrypted'] == true || room['encryption'] != null;
          // REQ-ROOM-008: surface a room's join_rule the same
          // way `encrypted` is already surfaced here — a
          // passthrough of whatever the server reports, not
          // fabricated. Most directory servers only publish
          // fully public rooms, so this mainly matters for
          // homeservers/proxies that do include it.
          final joinRule = room['join_rule']?.toString();
          final restricted =
              joinRule == 'restricted' || joinRule == 'knock_restricted';
          final alias = room['canonical_alias']?.toString() ?? '';
          // REQ-ROOM-012: "In dialogs and lists, verify
          // spaces and rooms are visually distinguished" —
          // this list previously had no room/space
          // distinction at all. The publicRooms chunk
          // carries `room_type` (MSC1772) exactly like a
          // synced room's own creation_content.type, mapped
          // to `is_space` in room_to_json (lib.rs) — same
          // "Space" pill styling as chat_list_item.dart and
          // chat_view.dart use, for a single consistent
          // visual language across the app.
          final isSpaceEntry = room['room_type']?.toString() == 'm.space';
          return Tooltip(
            message: l10n.roomDirectoryRoomPreviewTooltip,
            child: ListTile(
              leading: BCHoverTip(
                semanticsTooltip: true,
                message: l10n.roomDirectoryRoomAvatarTooltip,
                child: BCAvatar(
                  avatarUrl: room['avatar_url']?.toString(),
                  name: name,
                  radius: 16,
                  resolveMxc: _backend.resolveMxc,
                ),
              ),
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (isSpaceEntry) ...[
                        const SizedBox(width: 6),
                        BCHoverTip(
                          semanticsTooltip: true,
                          message: l10n.roomDirectorySpaceTooltip,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: Theme.of(
                                ctx,
                              ).colorScheme.surfaceContainerHigh,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              l10n.space,
                              style: TextStyle(
                                fontSize: 10,
                                color: Theme.of(
                                  ctx,
                                ).colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      ],
                      if (memberCount != null) ...[
                        const SizedBox(width: 6),
                        Icon(
                          Icons.people,
                          size: 14,
                          color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                        ),
                        Text(
                          l10n.roomDirectoryMembersInline(memberCount),
                          style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (encrypted) ...[
                        const SizedBox(width: 4),
                        Icon(
                          Icons.lock_outline,
                          size: 14,
                          color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                        ),
                      ],
                      if (restricted) ...[
                        const SizedBox(width: 4),
                        Tooltip(
                          message: l10n.requiresSpaceMembershipTooltip,
                          child: Icon(
                            Icons.shield_outlined,
                            size: 14,
                            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (alias.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Text(
                        alias,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                          color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
              subtitle: alreadyJoined
                  ? Text.rich(
                      TextSpan(
                        text: topic.isEmpty
                            ? l10n.roomDirectoryMembersOnly(memberCountLabel)
                            : l10n.roomDirectoryMembersWithTopic(
                                memberCountLabel,
                                topic,
                              ),
                        children: [
                          TextSpan(
                            text: l10n.roomDirectoryJoinedSuffix,
                            style: TextStyle(
                              color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    )
                  : Text(
                      topic.isEmpty
                          ? l10n.roomDirectoryMembersOnly(memberCountLabel)
                          : l10n.roomDirectoryMembersWithTopic(
                              memberCountLabel,
                              topic,
                            ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.link),
                    tooltip: l10n.roomDirectoryCopyLinkTooltip,
                    onPressed: () {
                      Clipboard.setData(
                        ClipboardData(text: 'https://matrix.to/#/$roomId'),
                      );
                      if (ctx.mounted) {
                        ScaffoldMessenger.of(ctx).showSnackBar(
                          SnackBar(content: Text(l10n.roomDirectoryLinkCopied)),
                        );
                      }
                    },
                  ),
                  if (_joiningRoomId == roomId)
                    const SizedBox(
                      width: 24,
                      height: 24,
                      child: Padding(
                        padding: EdgeInsets.all(4),
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  else if (alreadyJoined)
                    Icon(
                      Icons.check,
                      color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                    )
                  else
                    BCHoverTip(
                      semanticsTooltip: true,
                      message: l10n.roomDirectoryJoinTooltip,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Text(
                          l10n.join,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: Theme.of(ctx).colorScheme.primary,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              onTap: () async {
                // FC #2450: open already-joined rooms directly.
                if (alreadyJoined) {
                  if (ctx.mounted)
                    context.go(roomLocation(roomId));
                  return;
                }
                if (_joiningRoomId == roomId) return;
                final confirmed = await confirmDialog(
                  ctx,
                  title: l10n.roomDirectoryJoinDialogTitle(name),
                  message: l10n.roomDirectoryJoinDialogMessage,
                  confirmLabel: l10n.join,
                );
                if (!confirmed || !mounted) return;
                setState(() => _joiningRoomId = roomId);
                try {
                  await _backend.joinRoom(roomId);
                  if (!mounted) return;
                  setState(() => _joiningRoomId = null);
                  if (!ctx.mounted) return;
                  ScaffoldMessenger.of(ctx).showSnackBar(
                    SnackBar(
                      content: Text(l10n.roomDirectoryJoinedSnackbar(name)),
                    ),
                  );
                  context.go(roomLocation(roomId));
                } catch (e) {
                  if (!mounted) return;
                  setState(() => _joiningRoomId = null);
                  if (ctx.mounted) {
                    ScaffoldMessenger.of(ctx).showSnackBar(
                      SnackBar(
                        content: Text(l10n.roomDirectoryJoinFailed('$e')),
                      ),
                    );
                  }
                }
              },
            ),
          );
        }
        if (_loadingMore) {
          return const Padding(
            padding: EdgeInsets.all(12),
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        if (_nextBatch != null &&
            !_loadingMore &&
            i == visibleRooms.length + 1) {
          return Padding(
            padding: const EdgeInsets.all(12),
            child: Center(
              child: Tooltip(
                message: l10n.roomDirectoryLoadMoreTooltip,
                child: OutlinedButton(
                  onPressed: _loadMore,
                  child: Text(l10n.roomDirectoryLoadMore),
                ),
              ),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.all(12),
          child: Center(
            child: Text(
              _nextBatch == null
                  ? l10n.roomDirectoryNoMoreRooms
                  : l10n.roomDirectoryLoadedCount(_rooms.length),
              style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                color: Theme.of(ctx).colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ),
        );
      },
    );
  }
}
