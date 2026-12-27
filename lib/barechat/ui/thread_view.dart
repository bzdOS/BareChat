// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: REQ-CHAT-058 — a dedicated thread view: the root message plus
///   every reply carrying a real `m.thread` relation to it (MSC3440/
///   "Threading"), with its own composer to reply within the thread.
///
/// Scope (this is the partial-but-genuine subset of full Matrix threading —
/// the rest of threading is not implemented): replies here are real `m.thread`-related events sent via
/// [ChatController.sendThreadReply], so any other Matrix client renders
/// them as proper thread replies too. The screen asks the server for the
/// thread's own replies (`getThreadRelations`, paged with the `from` token,
/// decrypted by the core) and merges them with the replies already in the
/// main timeline's [ChatController.events], so replies older than the main
/// view's loaded window are reachable. Opening it sends a threaded read
/// receipt and records the thread's reply count as seen.
import 'dart:async';

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart' show RustSdkBackend;
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/thread_unread.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/day_divider.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

class BCThreadView extends StatefulWidget {
  final String roomId;
  final BCEvent rootEvent;
  final ChatController controller;
  final String Function(String) resolveMxc;
  final String? currentUserId;

  /// REQ-CHAT-038 (issue #2116): forwarded to every [BCMessageBubble] in
  /// this thread so a bridged sender's "via `<bridge>`" tag stays suppressed
  /// here too when the underlying room is a DM — matching the main
  /// timeline's behavior instead of only suppressing it there.
  final bool isDirectRoom;

  /// Room-member display names by user id (nickname > this > localpart).
  final Map<String, String> memberNames;

  /// Loads one page of the thread's replies from the server; `from` is the
  /// previous page's `next_batch` (null for the first page). Defaults to
  /// [BareChatBackend.getThreadRelations] for this room and root.
  final Future<BCThreadPage> Function(String? from)? loadPage;

  /// Sends the threaded read receipt up to the given event. Defaults to
  /// [BareChatBackend.markThreadRead] for this room and root.
  final Future<void> Function(String eventId)? sendThreadRead;

  const BCThreadView({
    super.key,
    required this.roomId,
    required this.rootEvent,
    required this.controller,
    required this.resolveMxc,
    required this.currentUserId,
    this.isDirectRoom = false,
    this.memberNames = const {},
    this.loadPage,
    this.sendThreadRead,
  });

  @override
  State<BCThreadView> createState() => _BCThreadViewState();
}

class _BCThreadViewState extends State<BCThreadView>
    with ErrorHandler<BCThreadView> {
  final BareChatBackend _facade = BareChatBackend.screen();
  // REQ-CHAT-058 verify: "Navigate away and back; verify scroll position in
  // the thread is restored." A module-level, in-memory cache gives instant,
  // synchronous restoration within the same app session (ScrollController's
  // own initialScrollOffset needs a value synchronously at construction
  // time, before any async read could complete). [_persistedOffsetKey]'s
  // SharedPreferences entry below additionally survives an app restart,
  // where this in-memory map starts out empty.
  static final Map<String, double> _scrollOffsets = {};

  static String _persistedOffsetKey(String rootEventId) =>
      'thread_scroll_offset_$rootEventId';

  late final ScrollController _scrollController;
  final _textController = TextEditingController();
  bool _sending = false;

  /// Replies the server returned for this thread, by event id.
  final Map<String, BCEvent> _fetched = {};
  String? _nextBatch;
  bool _loading = false;
  String? _loadError;
  String? _lastReceiptEventId;

  @override
  void initState() {
    super.initState();
    final inMemory = _scrollOffsets[widget.rootEvent.id];
    _scrollController = ScrollController(initialScrollOffset: inMemory ?? 0);
    // REQ-CHAT-058: track the offset continuously via a listener rather
    // than reading _scrollController.position.pixels once in dispose()
    // below — Flutter disposes child elements before their parents, so by
    // the time *this* State's dispose() runs, the ListView's underlying
    // Scrollable has typically already detached from _scrollController
    // (hasClients already false), which silently dropped every scroll
    // position before this fix (caught by a real widget test, not just
    // code reading).
    _scrollController.addListener(_onScroll);
    widget.controller.addListener(_onControllerChanged);
    // Only worth restoring from disk when this session has no in-memory
    // value yet — the in-memory one (just used above) is always at least
    // as fresh, since it's written on every scroll change including
    // whatever led to this same persisted value.
    if (inMemory == null) _restorePersistedOffset();
    _loadPage(null);
  }

  /// Fetches one page of the thread's replies from the server and merges it
  /// into [_fetched]. A failure is shown in the screen with a retry, never
  /// swallowed: the replies already in the main timeline stay visible.
  Future<void> _loadPage(String? from) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final page =
          await (widget.loadPage?.call(from) ??
              _facade.getThreadRelations(
                widget.roomId,
                widget.rootEvent.id,
                from: from,
              ));
      if (!mounted) return;
      setState(() {
        for (final json in page.events) {
          final e = BCEvent.fromJson(json);
          if (e.id.isEmpty || e.isInvisibleForPreview) continue;
          _fetched[e.id] = e;
        }
        _nextBatch = page.nextBatch?.isNotEmpty == true ? page.nextBatch : null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = '$e';
      });
    }
    _recordRead();
  }

  /// Opening the thread reads it: record the reply count as seen (the thread's
  /// own unread count restarts from it) and tell the server with a receipt
  /// that names the thread. Skipped for the receipt when the user turned
  /// "Send read receipts" off.
  void _recordRead() {
    if (!mounted) return;
    final replies = _replies;
    final count = threadReplyCountOf(widget.rootEvent, replies);
    unawaited(ThreadSeen.markSeen(widget.rootEvent.id, count));
    if (!AppState().boolOf(SettingKeys.sendReadReceipts)) return;
    final target = replies.isNotEmpty ? replies.last.id : widget.rootEvent.id;
    if (target == _lastReceiptEventId || target.startsWith('~')) return;
    _lastReceiptEventId = target;
    final send =
        widget.sendThreadRead ??
        (String id) => _facade.markThreadRead(
          widget.roomId,
          widget.rootEvent.id,
          id,
        );
    unawaited(
      Future<void>.sync(() => send(target)).catchError((Object e) {
        // A receipt nobody can act on: allow the next change to retry it.
        _lastReceiptEventId = null;
      }),
    );
  }

  void _onScroll() {
    _scrollOffsets[widget.rootEvent.id] = _scrollController.position.pixels;
  }

  /// REQ-CHAT-058: hydrate the scroll offset saved by a previous app run.
  /// Runs asynchronously (SharedPreferences has no synchronous read) and
  /// jumps to the saved position once the thread's ListView actually has a
  /// scrollable extent to jump within — reading immediately after the
  /// SharedPreferences await would often race the first build/layout.
  Future<void> _restorePersistedOffset() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getDouble(_persistedOffsetKey(widget.rootEvent.id));
    if (saved == null || saved <= 0 || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final max = _scrollController.position.maxScrollExtent;
      _scrollController.jumpTo(saved.clamp(0, max));
    });
  }

  void _onControllerChanged() {
    if (!mounted) return;
    setState(() {});
    _recordRead();
  }

  @override
  void dispose() {
    // REQ-CHAT-058: persist across app restarts too, using whatever
    // _onScroll last recorded (see initState — reading
    // _scrollController.position directly here is unreliable, since a
    // child Scrollable typically detaches before this runs). Fire-and-
    // forget is fine — a scroll-position save is best-effort, and this
    // widget (and its SharedPreferences instance) is already mid-teardown.
    final offset = _scrollOffsets[widget.rootEvent.id];
    if (offset != null) {
      unawaited(
        SharedPreferences.getInstance().then(
          (prefs) =>
              prefs.setDouble(_persistedOffsetKey(widget.rootEvent.id), offset),
        ),
      );
    }
    _scrollController.removeListener(_onScroll);
    widget.controller.removeListener(_onControllerChanged);
    _scrollController.dispose();
    _textController.dispose();
    super.dispose();
  }

  /// The thread's replies, oldest first: the main timeline's loaded replies
  /// (they carry local edits and send state) plus whatever the server
  /// returned for the thread, one entry per event id.
  List<BCEvent> get _replies {
    final local =
        widget.controller.groupedThreadReplies()[widget.rootEvent.id] ??
        const <BCEvent>[];
    if (_fetched.isEmpty) return local;
    // The local object wins over the fetched one with the same id; the merged
    // order (oldest first, one entry per id) is the core's
    // (barechat_order_events).
    final byId = <String, BCEvent>{..._fetched};
    for (final e in local) {
      byId[e.id] = e;
    }
    final order = RustSdkBackend.orderEvents([
      for (final e in byId.values) {'id': e.id, 'ts': e.originServerTs},
    ])[''];
    return [for (final id in order ?? const <String>[]) byId[id]!];
  }

  bool _isOutgoing(BCEvent e) => e.senderId == widget.currentUserId;

  Future<void> _send() async {
    final text = _textController.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    final replies = _replies;
    final latest = replies.isNotEmpty ? replies.last.id : widget.rootEvent.id;
    try {
      await widget.controller.sendThreadReply(
        widget.rootEvent.id,
        latest,
        text,
      );
      _textController.clear();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(L10n.of(context).threadViewFailedToSend('$e')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Widget _bubbleFor(BCEvent event) {
    final outgoing = _isOutgoing(event);
    return BCMessageBubble(
      event: event,
      roomId: widget.roomId,
      outgoing: outgoing,
      notEncrypted: widget.controller.eventCameInClear(event),
      canRedactOthers: widget.controller.canRedactOthers,
      isDirectRoom: widget.isDirectRoom,
      senderDisplayName: widget.memberNames[event.senderId],
      reactions: const [],
      resolveMxc: widget.resolveMxc,
      onReact: (r) =>
          widget.controller.sendReaction(event.id, r, onError: showError),
      onDelete: () => widget.controller.deleteMessage(event),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final replies = _replies;
    return Scaffold(
      appBar: AppBar(
        title: Semantics(
          header: true,
          child: Text(l10n.threadViewAppBarTitle(replies.length)),
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              controller: _scrollController,
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [
                if (_nextBatch != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: TextButton(
                      onPressed: _loading ? null : () => _loadPage(_nextBatch),
                      child: Text(l10n.threadViewLoadEarlier),
                    ),
                  ),
                BCDayDivider(timestampMs: widget.rootEvent.originServerTs),
                _bubbleFor(widget.rootEvent),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Divider(color: theme.colorScheme.outlineVariant),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(
                          l10n.threadViewReplyCount(replies.length),
                          style: TextStyle(
                            fontSize: 11,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Divider(color: theme.colorScheme.outlineVariant),
                      ),
                    ],
                  ),
                ),
                for (final (i, reply) in replies.indexed) ...[
                  if (!isSameDay(
                    (i == 0 ? widget.rootEvent : replies[i - 1]).originServerTs,
                    reply.originServerTs,
                  ))
                    BCDayDivider(timestampMs: reply.originServerTs),
                  _bubbleFor(reply),
                ],
                if (_loading)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Center(
                      child: Text(
                        l10n.threadViewLoading,
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                if (_loadError != null)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            l10n.threadViewLoadFailed(_loadError!),
                            style: TextStyle(color: theme.colorScheme.error),
                          ),
                        ),
                        TextButton(
                          onPressed: () => _loadPage(null),
                          child: Text(l10n.retry),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _textController,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: InputDecoration(
                        hintText: l10n.threadViewReplyHint,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            BCTokens.radiusInput,
                          ),
                          borderSide: BorderSide.none,
                        ),
                        filled: true,
                        fillColor: theme.colorScheme.surfaceContainerHighest,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  // REQ-PLAT-025: the main chat composer's own Send button
                  // (chat_input.dart's BCInputBar) has a Tooltip — this
                  // thread-reply composer's identical action had none.
                  IconButton(
                    icon: const BCIcon(BCIcons.send),
                    tooltip: l10n.send,
                    onPressed: _sending ? null : _send,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// REQ-CHAT-058: "Verify a feature to list all threads is accessible" — a
/// bottom sheet listing every thread root in [controller], with its reply
/// count, tapping through to [BCThreadView]. A root whose own event is not
/// in the loaded timeline still gets its row (its loaded replies name it);
/// its title and sender are resolved through `getEvent` for the row, and a
/// tap resolves it the same way before opening the thread.
///
/// [resolveRootEventJson] loads one root's get-event answer by event id;
/// defaults to [BareChatBackend.getEvent] for this room.
void showThreadListSheet(
  BuildContext context, {
  required String roomId,
  required ChatController controller,
  required String Function(String) resolveMxc,
  required String? currentUserId,
  bool isDirectRoom = false,
  Map<String, String> memberNames = const {},
  Future<String?> Function(String eventId)? resolveRootEventJson,
}) {
  final facade = BareChatBackend.screen();
  final resolvedRoots = <String, BCEvent>{};
  var resolveStarted = false;

  Future<BCEvent?> resolveRoot(String rootId) async {
    final known = resolvedRoots[rootId];
    if (known != null) return known;
    final fetch =
        resolveRootEventJson ?? (id) => facade.getEvent(roomId, id);
    final String? json;
    try {
      json = await fetch(rootId);
    } catch (_) {
      return null;
    }
    final root = threadRootFromGetEventJson(json, rootId);
    if (root != null) resolvedRoots[rootId] = root;
    return root;
  }

  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheetState) {
        final l10n = L10n.of(ctx);
        final grouped = controller.groupedThreadReplies();
        // One row per thread root — loaded replies name their root even
        // when the root event itself is outside the loaded timeline.
        final rootIds = threadSheetRootIds(controller.events, grouped);
        final loadedById = {for (final e in controller.events) e.id: e};
        // Title the not-yet-loaded roots from the local store up front so
        // the rows read as their roots, not as placeholders; a failure
        // leaves the fallback title and the tap resolves again.
        if (!resolveStarted) {
          resolveStarted = true;
          final missing = [
            for (final id in rootIds)
              if (!loadedById.containsKey(id)) id,
          ];
          if (missing.isNotEmpty) {
            unawaited(
              Future.wait(missing.map(resolveRoot)).then((_) {
                if (ctx.mounted) setSheetState(() {});
              }),
            );
          }
        }
        // controller.events is the timeline newest first: the sheet keeps it.
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.threadViewSheetTitle,
                  style: Theme.of(ctx).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                if (rootIds.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      l10n.threadViewNoThreadsYet,
                      style: TextStyle(
                        fontStyle: FontStyle.italic,
                        color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  )
                else
                  Flexible(
                    child: ListView(
                      addAutomaticKeepAlives: false,
                      shrinkWrap: true,
                      children: [
                        for (final rootId in rootIds)
                          Builder(
                            builder: (rowCtx) {
                              final root =
                                  loadedById[rootId] ?? resolvedRoots[rootId];
                              final replies = grouped[rootId] ?? const [];
                              final count = root != null
                                  ? threadReplyCountOf(root, replies)
                                  : replies.length;
                              final senderId =
                                  root?.senderId ??
                                  (replies.isNotEmpty
                                      ? replies.last.senderId
                                      : null);
                              return ListTile(
                                leading: const BCIcon(BCIcons.thread),
                                title: Text(
                                  root?.body?.isNotEmpty == true
                                      ? root!.body!
                                      : l10n.threadViewNoTextFallback,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  l10n.threadViewSheetSubtitle(
                                    senderId != null
                                        ? displayNameFor(
                                            senderId,
                                            AppState().nicknames,
                                            memberNames,
                                          )
                                        : '',
                                    count,
                                  ),
                                ),
                                trailing: Builder(
                                  builder: (_) {
                                    final unread = threadUnreadCountOf(
                                      total: count,
                                      seen: ThreadSeen.seenCount(rootId),
                                      participated:
                                          root?.threadSummaryParticipated ??
                                          false,
                                    );
                                    return unread > 0
                                        ? Text(l10n.threadSummaryUnread(unread))
                                        : const SizedBox.shrink();
                                  },
                                ),
                                onTap: () async {
                                  // START_THREAD_SHEET_OPEN_ROOT
                                  // purpose: open the tapped root's thread,
                                  // resolving a not-loaded root through
                                  // getEvent first; when even that fails,
                                  // an id-only root still opens the thread,
                                  // whose replies load by root id.
                                  final rootEvent =
                                      root ??
                                      await resolveRoot(rootId) ??
                                      BCEvent(rootId);
                                  if (!context.mounted) return;
                                  if (ctx.mounted) Navigator.pop(ctx);
                                  Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => BCThreadView(
                                        roomId: roomId,
                                        rootEvent: rootEvent,
                                        controller: controller,
                                        resolveMxc: resolveMxc,
                                        currentUserId: currentUserId,
                                        memberNames: memberNames,
                                        isDirectRoom: isDirectRoom,
                                      ),
                                    ),
                                  );
                                  // END_THREAD_SHEET_OPEN_ROOT
                                },
                              );
                            },
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
