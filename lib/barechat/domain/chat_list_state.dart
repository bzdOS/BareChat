// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: The chat list as the Rust core's ChatListModel hands it over:
///   which rooms show, in which section and order, and each row's unread and
///   mention flags and counts. Parsing only; every decision was made in the
///   core (`chat_list.rs`), the UI draws what is here.
/// input: the decoded `{"ok":true,"rev":N,"state":{...}}` map of
///   `barechat_chat_list_state` / `barechat_chat_list_compute`.
/// output: an immutable [ChatListState].
/// invariant: row order inside a section is the display order; the sections
///   read invites, favourites, active, inactive.
library;

/// One row of the core's chat list: the flags and counts the core decided.
/// The row's content (name, preview, avatar) is drawn from the room itself,
/// found by [id].
class ChatListRowView {
  final String id;
  final bool unread;
  final bool manuallyUnread;
  final bool mention;
  final bool inactive;
  final int notificationCount;
  final int highlightCount;

  const ChatListRowView({
    required this.id,
    this.unread = false,
    this.manuallyUnread = false,
    this.mention = false,
    this.inactive = false,
    this.notificationCount = 0,
    this.highlightCount = 0,
  });

  factory ChatListRowView.fromJson(Map<String, dynamic> j) => ChatListRowView(
    id: j['id']?.toString() ?? '',
    unread: j['unread'] == true,
    manuallyUnread: j['manually_unread'] == true,
    mention: j['mention'] == true,
    inactive: j['inactive'] == true,
    notificationCount: (j['notification_count'] as num?)?.toInt() ?? 0,
    highlightCount: (j['highlight_count'] as num?)?.toInt() ?? 0,
  );
}

/// The badge counts over every known room (not the filtered list).
class ChatListCounts {
  final int unreadRooms;
  final int invites;
  final int totalNotifications;

  /// Effectively archived rooms (REQ-FIND-009).
  final int archived;

  const ChatListCounts({
    this.unreadRooms = 0,
    this.invites = 0,
    this.totalNotifications = 0,
    this.archived = 0,
  });

  factory ChatListCounts.fromJson(Map<String, dynamic>? j) => ChatListCounts(
    unreadRooms: (j?['unread_rooms'] as num?)?.toInt() ?? 0,
    invites: (j?['invites'] as num?)?.toInt() ?? 0,
    totalNotifications: (j?['total_notifications'] as num?)?.toInt() ?? 0,
    archived: (j?['archived'] as num?)?.toInt() ?? 0,
  );
}

/// The whole chat list state of one core answer.
class ChatListState {
  final int rev;
  final List<ChatListRowView> invites;
  final List<ChatListRowView> favourites;
  final List<ChatListRowView> active;
  final List<ChatListRowView> inactive;
  final ChatListCounts counts;

  /// The folder names in use, in the core's display order (sorted).
  final List<String> folders;

  /// The ids of the spaces nobody lists as a child, ordered by the core
  /// (display name, then id): what the spaces sidebar walks.
  final List<String> topLevelSpaces;

  const ChatListState({
    this.rev = 0,
    this.invites = const [],
    this.favourites = const [],
    this.active = const [],
    this.inactive = const [],
    this.counts = const ChatListCounts(),
    this.folders = const [],
    this.topLevelSpaces = const [],
  });

  static const ChatListState empty = ChatListState();

  /// Parses the core's answer map (`{"ok":true,"rev":N,"state":{...}}`).
  factory ChatListState.fromJson(Map<String, dynamic> answer) {
    final state = answer['state'];
    if (state is! Map) return ChatListState.empty;
    final sections = state['sections'];
    List<ChatListRowView> rows(String key) {
      final l = sections is Map ? sections[key] : null;
      if (l is! List) return const [];
      return [
        for (final r in l)
          if (r is Map) ChatListRowView.fromJson(Map<String, dynamic>.from(r)),
      ];
    }

    return ChatListState(
      rev: (answer['rev'] as num?)?.toInt() ?? 0,
      invites: rows('invites'),
      favourites: rows('favourites'),
      active: rows('active'),
      inactive: rows('inactive'),
      counts: ChatListCounts.fromJson(
        state['counts'] is Map
            ? Map<String, dynamic>.from(state['counts'] as Map)
            : null,
      ),
      folders: [
        if (state['folders'] is List)
          for (final f in state['folders'] as List) f.toString(),
      ],
      topLevelSpaces: [
        if (state['top_level_spaces'] is List)
          for (final f in state['top_level_spaces'] as List) f.toString(),
      ],
    );
  }

  /// Every row in display order: invites, favourites, active, inactive.
  Iterable<ChatListRowView> get all sync* {
    yield* invites;
    yield* favourites;
    yield* active;
    yield* inactive;
  }

  /// The row of [id], or null when the list does not show it.
  ChatListRowView? rowOf(String id) {
    for (final r in all) {
      if (r.id == id) return r;
    }
    return null;
  }
}
