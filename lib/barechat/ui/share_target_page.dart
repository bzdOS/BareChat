// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: Room-picker shown when content arrives via the OS share sheet
/// (REQ-MEDIA-020/041, issues #1742/#971/#559/#1485) — the whole point is
/// that this dialog, not a silent default to whatever room was last open,
/// is what the user sees after sharing into BareChat.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/ui/room_location.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/incoming_share.dart';
import 'package:barechat/barechat/features/share_intent_handler.dart';
import 'package:barechat/barechat/ui/chat_controller.dart'
    show checkAttachmentSize;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

class BCShareTargetPage extends StatefulWidget {
  final List<SharedMediaFile> files;
  const BCShareTargetPage({super.key, required this.files});

  @override
  State<BCShareTargetPage> createState() => _BCShareTargetPageState();
}

class _BCShareTargetPageState extends State<BCShareTargetPage> {
  final _backend = BareChatBackend.screen();
  final _searchCtrl = TextEditingController();
  String _query = '';
  BCRoom? _sending;
  int _sentCount = 0;
  String? _error;
  Future<void>? _transfer;

  @override
  void initState() {
    super.initState();
    // REQ-CHAT-049: the homeserver upload limit is fetched in the background
    // and never inside a send, so start that fetch as the picker opens; by
    // the time a room is tapped the limit is usually known.
    try {
      _backend.serverUploadLimitBytes;
    } catch (_) {}
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    // the copies of this transfer go once nothing is reading them
    final files = widget.files;
    unawaited(
      (_transfer ?? Future<void>.value()).whenComplete(
        () => releaseShare(files),
      ),
    );
    super.dispose();
  }

  bool get _isTextShare =>
      widget.files.length == 1 && isSharedText(widget.files.first);

  String _summary(BuildContext context) {
    if (widget.files.isEmpty) return L10n.of(context).shareTargetNothingToShare;
    if (_isTextShare) {
      final text = widget.files.first.path;
      return text.length > 120 ? '${text.substring(0, 120)}…' : text;
    }
    final names = widget.files
        .map((f) => f.path.split(Platform.pathSeparator).last)
        .toList();
    return names.length == 1
        ? names.first
        : L10n.of(
            context,
          ).shareTargetFilesSummary(names.length, names.join(', '));
  }

  Future<void> _sendTo(BCRoom room) => _transfer = _send(room);

  Future<void> _send(BCRoom room) async {
    setState(() {
      _sending = room;
      _sentCount = 0;
      _error = null;
    });
    try {
      for (final file in widget.files) {
        await _sendOne(room.id, file);
        if (mounted) setState(() => _sentCount++);
      }
      if (mounted) {
        // Land in the room that was just shared to, confirming it worked —
        // exactly what issue #1742/#971 asked for instead of a silent
        // default to the previously-open room.
        context.go(roomLocation(room.id));
      }
    } on FileSystemException {
      // the exception names a path, which tells the user nothing
      if (mounted) _showError(L10n.of(context).couldNotReadSelectedFile);
    } catch (e) {
      if (mounted) _showError('$e');
    } finally {
      if (mounted) setState(() => _sending = null);
    }
  }

  void _showError(String error) =>
      setState(() => _error = L10n.of(context).shareTargetFailedToShare(error));

  Future<void> _sendOne(String roomId, SharedMediaFile file) async {
    if (isSharedText(file)) {
      final eventId = await _backend.sendTextMessage(roomId, file.path);
      if (eventId == null) throw Exception('send failed');
      return;
    }
    // REQ-CHAT-049: same size guard as ChatController.sendMedia, checked on
    // the file length before the file is read into memory or uploaded.
    final source = File(await readableSharedPath(file.path));
    checkAttachmentSize(
      await source.length(),
      serverLimitBytes: await _backend.serverUploadLimit(),
    );
    final bytes = await source.readAsBytes();
    final filename = file.path.split(Platform.pathSeparator).last;
    final mimeType =
        file.mimeType ??
        mimeTypeFromExtension(filename) ??
        'application/octet-stream';
    final msgtype =
        file.type == SharedMediaType.image || file.type == SharedMediaType.video
        ? msgTypeForMime(mimeType)
        : 'm.file';
    final media = await _backend.uploadMediaForRoom(
      roomId,
      bytes,
      mimeType,
      filename: filename,
    );
    if (media == null) throw Exception('upload failed');
    final json = jsonEncode({
      'body': filename,
      'msgtype': msgtype,
      ...media,
      'info': {'mimetype': mimeType, 'size': bytes.length},
    });
    final eventId = await _backend.sendMessage(roomId, json);
    if (eventId == null) throw Exception('send failed');
  }

  /// [BareChatBackend.rooms] reads a `late`-initialized field that's only
  /// set once `BareChatBackend.init()` has run — always true by the time
  /// any real screen renders (main.dart awaits it before the first
  /// `runApp(App())`), but guarded here anyway so this screen degrades to
  /// "no rooms yet" instead of crashing if it's ever reached before that
  /// (e.g. a share arriving in the sliver of time around app startup).
  List<BCRoom> get _allRooms {
    try {
      return _backend.roomsToPostInCoreOrder;
    } catch (_) {
      return const [];
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final q = _query.toLowerCase();
    final rooms = _allRooms
        .where(
          (r) =>
              (r.name?.toLowerCase().contains(q) ?? false) ||
              r.id.toLowerCase().contains(q),
        )
        .toList();
    final sending = _sending != null;
    return Scaffold(
      appBar: AppBar(
        title: Semantics(header: true, child: Text(l10n.shareTargetPageTitle)),
        leading: IconButton(
          tooltip: l10n.cancel,
          icon: const BCIcon(BCIcons.x),
          onPressed: sending ? null : () => Navigator.of(context).maybePop(),
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              _summary(context),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (sending)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 12),
                  // REQ-PLAT-033: a long room name previously had no
                  // Flexible/overflow guard here, so this Row could overflow
                  // horizontally — matching the Flexible(Text(...,
                  // overflow: TextOverflow.ellipsis)) idiom already used
                  // elsewhere in this file (the room-list ListTile titles
                  // below) instead of leaving it unbounded.
                  Flexible(
                    child: Text(
                      l10n.shareTargetSendingProgress(
                        _sending!.displayName,
                        _sentCount,
                        widget.files.length,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: TextField(
              controller: _searchCtrl,
              enabled: !sending,
              autofocus: true,
              decoration: InputDecoration(
                hintText: l10n.shareTargetSearchRoomsHint,
                prefixIcon: const BCIcon(BCIcons.search),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          Expanded(
            child: rooms.isEmpty
                ? Center(child: Text(l10n.shareTargetNoMatchingRooms))
                : ListView.builder(
                  addAutomaticKeepAlives: false,
                    itemCount: rooms.length,
                    itemBuilder: (context, i) {
                      final r = rooms[i];
                      return ListTile(
                        leading: BCAvatar(
                          radius: 20,
                          avatarUrl: r.avatarUrl,
                          name: r.name,
                          resolveMxc: _backend.resolveMxc,
                        ),
                        title: Text(
                          r.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        enabled: !sending,
                        onTap: () => _sendTo(r),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
