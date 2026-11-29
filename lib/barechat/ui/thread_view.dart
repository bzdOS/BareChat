// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: REQ-CHAT-058 — a dedicated thread view: the root message plus
///   every reply carrying a real `m.thread` relation to it (MSC3440/
///   "Threading"), with its own composer to reply within the thread.
///
/// Scope (this is the partial-but-genuine subset of full Matrix threading —
/// see the gap note in requirements/audit/chat_timeline.xml for what's
/// still missing): replies here are real `m.thread`-related events sent via
/// [ChatController.sendThreadReply], so any other Matrix client renders
/// them as proper thread replies too. This screen only ever shows replies
/// that are already present in the *main* timeline's currently-loaded
/// [ChatController.events] — it does not independently paginate the room
/// for older thread replies that aren't loaded yet in the main view.
import 'dart:async';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  const BCThreadView({
    super.key,
    required this.roomId,
    required this.rootEvent,
    required this.controller,
    required this.resolveMxc,
    required this.currentUserId,
    this.isDirectRoom = false,
    this.memberNames = const {},
  });

  @override
  State<BCThreadView> createState() => _BCThreadViewState();
}

class _BCThreadViewState extends State<BCThreadView> {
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
    if (mounted) setState(() {});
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

  List<BCEvent> get _replies =>
      widget.controller.groupedThreadReplies()[widget.rootEvent.id] ?? const [];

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
      canRedactOthers: widget.controller.canRedactOthers,
      isDirectRoom: widget.isDirectRoom,
      senderDisplayName: widget.memberNames[event.senderId],
      reactions: const [],
      resolveMxc: widget.resolveMxc,
      onReact: (r) => widget.controller.sendReaction(event.id, r),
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
                for (final reply in replies) _bubbleFor(reply),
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
                          borderRadius: BorderRadius.circular(20),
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
                    icon: const Icon(Icons.send),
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
/// bottom sheet listing every thread root currently loaded in [controller],
/// with its reply count, tapping through to [BCThreadView].
void showThreadListSheet(
  BuildContext context, {
  required String roomId,
  required ChatController controller,
  required String Function(String) resolveMxc,
  required String? currentUserId,
  bool isDirectRoom = false,
  Map<String, String> memberNames = const {},
}) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (ctx) {
      final l10n = L10n.of(ctx);
      final grouped = controller.groupedThreadReplies();
      final roots = <BCEvent>[];
      for (final rootId in grouped.keys) {
        final root = controller.events.where((e) => e.id == rootId).firstOrNull;
        if (root != null) roots.add(root);
      }
      roots.sort((a, b) => b.originServerTs.compareTo(a.originServerTs));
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
              if (roots.isEmpty)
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
                    shrinkWrap: true,
                    children: [
                      for (final root in roots)
                        ListTile(
                          leading: const Icon(Icons.forum_outlined),
                          title: Text(
                            root.body?.isNotEmpty == true
                                ? root.body!
                                : l10n.threadViewNoTextFallback,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            l10n.threadViewSheetSubtitle(
                              displayNameFor(
                                root.senderId,
                                AppState().nicknames,
                                memberNames,
                              ),
                              grouped[root.id]!.length,
                            ),
                          ),
                          onTap: () {
                            Navigator.pop(ctx);
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => BCThreadView(
                                  roomId: roomId,
                                  rootEvent: root,
                                  controller: controller,
                                  resolveMxc: resolveMxc,
                                  currentUserId: currentUserId,
                                  memberNames: memberNames,
                                  isDirectRoom: isDirectRoom,
                                ),
                              ),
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
  );
}
