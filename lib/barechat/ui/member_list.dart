// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_MEMBER_LIST
// purpose: Room member list screen — members sorted by power level, with presence and per-member actions.
// END_MEMBER_LIST

import 'package:barechat/barechat/ui/room_location.dart';
import 'dart:async';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/devices_page.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show MemberListIds, MemberListKeys;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/dialogs.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// REQ-SMALL-002: members of [members] currently knocking (FC #152) — asked
/// to join a restricted/knock-only room via chat_list.dart's "Request to
/// join" and awaiting a moderator's decision. Pulled out as a pure
/// predicate (mirroring chat_controller.dart's isAccountEvent/
/// isUnimportantStateEvent) so it's testable without a live backend;
/// [BCMemberListState._pendingKnocks] is just this over `_members`.
List<BCUser> pendingKnocks(List<BCUser> members) =>
    members.where((m) => m.membership == 'knock').toList();

/// How long the network member read may take before the page gives up and
/// shows an error row with a retry button. Just above the core's own
/// `JOB_NETWORK_TIMEOUT` (60 s), so the core's error normally arrives first.
const Duration memberRefreshTimeout = Duration(seconds: 65);

class BCMemberList extends StatefulWidget {
  final String roomId;

  /// The bound on the network member read; see [memberRefreshTimeout].
  final Duration refreshTimeout;
  const BCMemberList({
    super.key,
    required this.roomId,
    this.refreshTimeout = memberRefreshTimeout,
  });

  @override
  BCMemberListState createState() => BCMemberListState();
}

class BCMemberListState extends State<BCMemberList>
    with ErrorHandler<BCMemberList> {
  final BareChatBackend _backend = BareChatBackend.screen();
  List<BCUser> _members = [];
  bool _loading = true;
  bool _refreshing = false;
  int _loadGen = 0;
  String? _error;
  String _query = '';

  List<BCUser> get _filtered {
    if (_query.isEmpty) return _members;
    final q = _query.toLowerCase();
    return _members
        .where(
          (m) =>
              m.userId.toLowerCase().contains(q) ||
              (m.displayName?.toLowerCase().contains(q) ?? false),
        )
        .toList();
  }

  /// Surfaced as their own section below (see build()) so the room
  /// creator/moderator actually has a "join requests list" to see and act
  /// on, rather than this state only being visible as a small trailing
  /// label buried in the full member list (which still also shows them,
  /// same as any other non-join membership — this section is additive,
  /// not a replacement).
  List<BCUser> get _pendingKnocks => pendingKnocks(_members);

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// purpose: Fill the list without waiting on the network: the local store's
  ///   members show as soon as they arrive, the network read then replaces
  ///   them. The wait is bounded by [BCMemberList.refreshTimeout]; on failure
  ///   the local list stays and an error row with a retry button shows (the
  ///   full-page error only when there is no list at all).
  Future<void> _load() async {
    final gen = ++_loadGen;
    setState(() {
      _refreshing = true;
      _error = null;
      if (_members.isEmpty) _loading = true;
    });
    // Both reads start at once; a backend without a local-only read answers
    // the local one with the full list, which is harmless.
    final full = _backend
        .getMembers(widget.roomId)
        .timeout(widget.refreshTimeout);
    var fullOk = false;
    unawaited(
      _backend.getMembersLocal(widget.roomId).then((local) {
        if (!mounted || gen != _loadGen || fullOk || local.isEmpty) return;
        setState(() {
          _members = sortMembersByPowerLevel(local);
          _loading = false;
        });
      }, onError: (_) {}),
    );
    try {
      final members = await full;
      fullOk = true;
      if (!mounted || gen != _loadGen) return;
      setState(() {
        // REQ-ROOM-026: members sorted by power level (admins/moderators
        // first) rather than whatever order the homeserver returned them in.
        _members = sortMembersByPowerLevel(members);
        _loading = false;
        _refreshing = false;
      });
    } catch (e) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _loading = false;
        _refreshing = false;
        _error = e.toString();
      });
    }
  }

  /// purpose: The inline row shown above a list that is already on screen
  ///   when the network refresh failed or timed out: the error and a retry.
  Widget _refreshErrorRow(L10n l10n, ThemeData theme) => Container(
    key: const ValueKey('members-refresh-error'),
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
            style: TextStyle(color: theme.colorScheme.onErrorContainer),
          ),
        ),
        TextButton(onPressed: _load, child: Text(l10n.retry)),
      ],
    ),
  );

  Future<void> _inviteUser() async {
    final l10n = L10n.of(context);
    // REQ-ROOM-026: title matches room_settings.dart's "Invite Member"
    // dialog for the same action — previously this screen said "Invite
    // User" while room_settings.dart said "Invite Member" for identical
    // behavior (invite-by-user-id into the current room).
    final userId = await _inputDialog(
      l10n.memberListInviteMember,
      l10n.loginUserIdLabel,
      '@user:server.org',
    );
    if (userId == null || userId.isEmpty) return;
    try {
      await _backend.inviteUser(widget.roomId, userId);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.memberListInvited(userId))));
        _load();
      }
    } catch (e) {
      if (mounted) {
        showError(e, label: l10n.memberListFailedToInvite);
      }
    }
  }

  Future<void> _setPower(String userId, int level) async {
    final l10n = L10n.of(context);
    try {
      await _backend.setPowerLevel(widget.roomId, userId, level);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              level >= 100
                  ? l10n.memberListMadeAdmin(userId)
                  : l10n.memberListMadeModerator(userId),
            ),
          ),
        );
        _load();
      }
    } catch (e) {
      if (mounted) showError(e);
    }
  }

  Future<void> _kickUser(String userId) async {
    final l10n = L10n.of(context);
    final confirm = await confirmDialog(
      context,
      title: l10n.chatViewKickUserTitle,
      message: l10n.memberListKickConfirm(userId),
      confirmLabel: l10n.memberListKick,
      destructive: true,
    );
    if (!confirm) return;
    try {
      await _backend.kickUser(widget.roomId, userId);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.memberListKicked(userId))));
        _load();
      }
    } catch (e) {
      if (mounted) {
        showError(e, label: l10n.memberListFailedToKick);
      }
    }
  }

  Future<void> _banUser(String userId) async {
    final l10n = L10n.of(context);
    final reason = await _inputDialog(
      l10n.memberListBanUser,
      l10n.chatViewReportReasonHint,
      '',
    );
    if (reason == null) return;
    try {
      await _backend.banUser(
        widget.roomId,
        userId,
        reason: reason.isNotEmpty ? reason : null,
      );
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.memberListBanned(userId))));
        _load();
      }
    } catch (e) {
      if (mounted) {
        showError(e, label: l10n.memberListFailedToBan);
      }
    }
  }

  Future<void> _unbanUser(String userId) async {
    final l10n = L10n.of(context);
    try {
      await _backend.unbanUser(widget.roomId, userId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.memberListUnbanned(userId))),
        );
        _load();
      }
    } catch (e) {
      if (mounted) {
        showError(e, label: l10n.memberListFailedToUnban);
      }
    }
  }

  /// REQ-SMALL-002: approving a knock (FC #152) is, per the Matrix spec's
  /// async-knocking proposal, exactly an ordinary invite of the knocking
  /// user — no dedicated "accept knock" API exists or is needed; inviting
  /// them lets their client complete the join. Reuses the same
  /// `inviteUser` FFI call `_inviteUser()` above already uses.
  Future<void> _approveKnock(String userId) async {
    final l10n = L10n.of(context);
    try {
      await _backend.inviteUser(widget.roomId, userId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.memberListApprovedRequestToJoin(userId))),
        );
        _load();
      }
    } catch (e) {
      if (mounted) showError(e, label: l10n.memberListFailedToApprove);
    }
  }

  /// REQ-SMALL-002: rejecting a knock is, per the same spec proposal, an
  /// ordinary kick of the knocking user (moves their membership from
  /// "knock" to "leave", same as kicking a joined member) — reuses
  /// `kickUser`, the same FFI call `_kickUser()` above already uses.
  Future<void> _rejectKnock(String userId) async {
    final l10n = L10n.of(context);
    try {
      await _backend.kickUser(
        widget.roomId,
        userId,
        reason: l10n.memberListRequestToJoinDeclined,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.memberListRejectedRequestToJoin(userId))),
        );
        _load();
      }
    } catch (e) {
      if (mounted) showError(e, label: l10n.memberListFailedToReject);
    }
  }

  Future<String?> _inputDialog(String title, String label, String hint) async {
    final l10n = L10n.of(context);
    final ctrl = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          decoration: InputDecoration(labelText: label, hintText: hint),
          autofocus: true,
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: Text(l10n.ok),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final myId = _backend.userId;

    return Scaffold(
      appBar: AppBar(
        title: Semantics(
          header: true,
          child: Text(l10n.memberListMembersCount(_members.length)),
        ),
        actions: [
          IconButton(
            icon: const BCIcon(BCIcons.userPlus),
            tooltip: l10n.memberListInviteByID,
            onPressed: _inviteUser,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : (_error != null && _members.isEmpty)
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l10n.errorWithMessage(_error!)),
                  const SizedBox(height: 12),
                  FilledButton.tonal(
                    onPressed: _load,
                    child: Text(l10n.retry),
                  ),
                ],
              ),
            )
          : Column(
              children: [
                if (_refreshing)
                  const LinearProgressIndicator(
                    key: ValueKey('members-refreshing'),
                    minHeight: 2,
                  ),
                if (_error != null) _refreshErrorRow(l10n, theme),
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Tooltip(
                    message: l10n.memberListFindAMember,
                    child: TextField(
                      decoration: InputDecoration(
                        hintText: l10n.memberListSearchMembers,
                        prefixIcon: const BCIcon(BCIcons.search, size: 20),
                        isDense: true,
                      ),
                      onChanged: (v) => setState(() => _query = v),
                    ),
                  ),
                ),
                // REQ-SMALL-002: "join requests list visible to the room
                // creator" (FC #152) — a moderator previously had no way
                // to even see a knock except a small trailing label on
                // that user's row in the full member list below (still
                // shown there too); this is the actual "list" the
                // requirement's verify step describes, with the
                // Approve/Reject actions right on it.
                if (_pendingKnocks.isNotEmpty)
                  Container(
                    width: double.infinity,
                    color: theme.colorScheme.secondaryContainer.withValues(
                      alpha: 0.4,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                          child: Text(
                            l10n.memberListJoinRequestsCount(
                              _pendingKnocks.length,
                            ),
                            style: theme.textTheme.labelLarge,
                          ),
                        ),
                        for (final knocker in _pendingKnocks)
                          ListTile(
                            dense: true,
                            leading: BCAvatar(
                              avatarUrl: knocker.avatarUrl,
                              name: avatarInitialName(knocker.displayName, knocker.userId),
                            ),
                            title: Text(
                              knocker.displayName ?? knocker.userId,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              knocker.userId,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Tooltip(
                                  message:
                                      l10n.memberListApproveInvitesThemToJoin,
                                  child: IconButton(
                                    icon: const BCIcon(
                                      BCIcons.checkCircle,
                                    ),
                                    onPressed: () =>
                                        _approveKnock(knocker.userId),
                                  ),
                                ),
                                Tooltip(
                                  message: l10n.memberListRejectThisRequest,
                                  child: IconButton(
                                    icon: const BCIcon(BCIcons.xCircle),
                                    onPressed: () =>
                                        _rejectKnock(knocker.userId),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                Expanded(
                  child: _filtered.isEmpty
                      ? Center(
                          child: Text(
                            _query.isNotEmpty
                                ? l10n.memberListNoMembersFound
                                : l10n.memberListNoMembers,
                            style: TextStyle(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        )
                      : ListView.builder(
                          itemCount: _filtered.length,
                          itemBuilder: (context, index) {
                            final member = _filtered[index];
                            final isMe = member.userId == myId;
                            // REQ-MISC-010: a viewer-set local nickname (if
                            // any) overrides the raw Matrix displayname here,
                            // same as the message-bubble sender header.
                            final displayName = resolveNickname(
                              member.userId,
                              AppState().nicknames,
                              member.displayName ?? member.userId,
                            );
                            final membership =
                                member.membership?.toString().split('.').last ??
                                '';

                            // roleKey is a stable, non-displayed marker used only
                            // for the 'Admin'-vs-other styling below; role is the
                            // localized short badge text actually shown.
                            final roleKey = member.powerLevel != null
                                ? (member.powerLevel! >= 100
                                      ? 'Admin'
                                      : member.powerLevel! >= 50
                                      ? 'Mod'
                                      : null)
                                : null;
                            final role = roleKey == 'Admin'
                                ? l10n.admin
                                : roleKey == 'Mod'
                                ? l10n.memberListRoleMod
                                : null;
                            final powerLabel =
                                member.powerLevel != null &&
                                    member.powerLevel! >= 100
                                ? l10n.admin
                                : member.powerLevel != null &&
                                      member.powerLevel! >= 50
                                ? l10n.moderator
                                : l10n.memberListRoleMember;
                            final tile = ListTile(
                              onTap: () => _showProfile(context, member),
                              leading: BCAvatar(
                                // REQ-THEME-030 (FC #618): "Hide my profile
                                // picture" only ever affects how *this* client
                                // renders *your own* avatar — it can't control
                                // what other users' clients show, since that's
                                // the actual account avatar on the homeserver.
                                avatarUrl:
                                    isMe && AppState().boolOf(SettingKeys.hideMyAvatar)
                                    ? null
                                    : member.avatarUrl,
                                name: avatarInitialName(displayName, member.userId),
                              ),
                              title: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      displayName,
                                      overflow: TextOverflow.ellipsis,
                                      // REQ-PLAT-037: the member/contact list's
                                      // display-name text now honors the
                                      // user-adjustable "Message font size"
                                      // setting (AppState 'fontSize', default
                                      // 14.5 — same setting/default
                                      // message_bubble.dart's body text uses),
                                      // instead of only ever rendering at
                                      // ListTile's fixed default title size.
                                      style: TextStyle(
                                        fontSize: AppState().doubleOf(
                                          SettingKeys.fontSize,
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (role != null) ...[
                                    const SizedBox(width: 4),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: roleKey == 'Admin'
                                            ? theme.colorScheme.tertiary
                                            : theme
                                                  .colorScheme
                                                  .secondaryContainer,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        role,
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w600,
                                          color: roleKey == 'Admin'
                                              ? theme.colorScheme.onTertiary
                                              : theme
                                                    .colorScheme
                                                    .onSecondaryContainer,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              subtitle: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(member.userId),
                                  Text(
                                    l10n.memberListPowerLevel(powerLabel),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                              trailing:
                                  membership.isNotEmpty && membership != 'join'
                                  ? Text(
                                      membership,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                      ),
                                    )
                                  : null,
                              onLongPress: isMe
                                  ? null
                                  : () => _showMemberMenu(context, member),
                            );
                            final semanticTile = withSemanticsId(
                              MemberListIds.memberRow,
                              tile,
                            );
                            return isMe
                                ? Tooltip(
                                    message: l10n.memberListThisIsYou,
                                    child: semanticTile,
                                  )
                                : semanticTile;
                          },
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(
                    l10n.memberListModeratedHere,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  void _showProfile(BuildContext context, BCUser member) {
    final l10n = L10n.of(context);
    // REQ-THEME-030 (FC #618): keep this in sync with the list-row check
    // above — tapping your own row shouldn't reveal the picture the row
    // itself just hid.
    final hideThisAvatar =
        member.userId == _backend.userId && AppState().boolOf(SettingKeys.hideMyAvatar);
    // REQ-MISC-010: same nickname override as the row title above.
    final displayName = resolveNickname(
      member.userId,
      AppState().nicknames,
      member.displayName ?? member.userId,
    );
    final hasNickname = AppState().nicknameFor(member.userId) != null;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                BCAvatar(
                  radius: 32,
                  avatarUrl: hideThisAvatar ? null : member.avatarUrl,
                  name: avatarInitialName(displayName, member.userId),
                ),
                const SizedBox(height: 8),
                Text(displayName, style: Theme.of(context).textTheme.titleLarge),
                Text(
                  member.userId,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 16),
                ListTile(
                  leading: const BCIcon(BCIcons.thread),
                  title: Text(l10n.chatViewDirectMessage),
                  onTap: () async {
                    Navigator.pop(ctx);
                    final dmId = await _backend.createRoom(
                      isDm: true,
                      inviteUserIds: [member.userId],
                    );
                    if (!context.mounted) return;
                    Navigator.pop(context);
                    if (dmId != null) {
                      // ignore: use_build_context_synchronously
                      context.push(roomLocation(dmId));
                    }
                  },
                ),
                ListTile(
                  leading: const BCIcon(BCIcons.copy),
                  title: Text(l10n.memberListCopyUserId),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: member.userId));
                    Navigator.pop(ctx);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.memberListUserIdCopied)),
                    );
                  },
                ),
                ListTile(
                  leading: const BCIcon(BCIcons.badge),
                  title: Text(l10n.memberListCopyDisplayName),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: displayName));
                    Navigator.pop(ctx);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.memberListDisplayNameCopied)),
                    );
                  },
                ),
                ListTile(
                  leading: const BCIcon(BCIcons.at),
                  title: Text(l10n.memberListCopyMention),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: '@${member.userId}'));
                    Navigator.pop(ctx);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.chatViewMentionCopied)),
                    );
                  },
                ),
                // REQ-MISC-010 (FC #2827/#991): "Personalize how they appear in
                // the app" — a purely local alias, never sent to the homeserver
                // or seen by anyone else, shown wherever this user's name is
                // rendered in this client (message-bubble sender header, this
                // member list). Available for any member, including yourself
                // (the requirement's own "for themselves or for another
                // contact" wording).
                withSemanticsId(
                  MemberListIds.setNickname,
                  ListTile(
                    leading: const BCIcon(BCIcons.pencil),
                    title: Text(l10n.memberListSetNickname),
                    onTap: () {
                      Navigator.pop(ctx);
                      _editNickname(context, member);
                    },
                  ),
                ),
                if (hasNickname)
                  ListTile(
                    leading: const Icon(Icons.edit_off_outlined),
                    title: Text(l10n.memberListRemoveNickname),
                    onTap: () async {
                      Navigator.pop(ctx);
                      await AppState().setNickname(member.userId, null);
                      if (mounted) setState(() {});
                    },
                  ),
                Tooltip(
                  message: l10n.memberListRemoveFromTheRoom,
                  child: withSemanticsId(
                    MemberListIds.removeMember,
                    ListTile(
                      leading: const BCIcon(BCIcons.block),
                      title: Text(l10n.memberListKick),
                      onTap: () {
                        Navigator.pop(ctx);
                        _kickUser(member.userId);
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// REQ-MISC-010: prompts for a new local nickname for [member] and
  /// persists it via `AppState().setNickname` — purely client-side, not a
  /// Matrix API call (there is no such concept server-side; see
  /// AppState._nicknames' doc comment for why).
  Future<void> _editNickname(BuildContext context, BCUser member) async {
    final l10n = L10n.of(context);
    final current = AppState().nicknameFor(member.userId);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => BCInputDialog(
        title: l10n.memberListSetNickname,
        label: l10n.memberListNickname,
        hint: current ?? member.displayName ?? member.userId,
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    await AppState().setNickname(member.userId, name.trim());
    if (mounted) setState(() {});
  }

  void _showMemberMenu(BuildContext context, BCUser member) {
    final l10n = L10n.of(context);
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  member.displayName ?? member.userId,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              // REQ-E2EE-008: "look up and verify another Matrix user's
              // devices" — previously there was no UI for this at all (only
              // same-account, same-session device verification existed via
              // Settings > Devices). Opens the same BCDevicesPage/SAS-
              // verification flow already used for own devices, generalized
              // to take an arbitrary target user (see devices_page.dart's
              // otherUserId param and _targetUserId getter).
              ListTile(
                leading: const BCIcon(BCIcons.shieldCheck),
                title: Text(l10n.memberListVerifyDevices),
                subtitle: Text(l10n.memberListCompareEmojiToEstablishTrust),
                onTap: () {
                  Navigator.pop(ctx);
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => BCDevicesPage(
                        otherUserId: member.userId,
                        otherDisplayName: member.displayName,
                      ),
                    ),
                  );
                },
              ),
              // REQ-SMALL-002: also reachable from here (same discoverable
              // long-press menu every other moderation action lives in), not
              // just the dedicated "Join requests" section above.
              if (member.membership == 'knock') ...[
                ListTile(
                  leading: const BCIcon(BCIcons.checkCircle),
                  title: Text(l10n.memberListApproveRequestToJoin),
                  onTap: () {
                    Navigator.pop(ctx);
                    _approveKnock(member.userId);
                  },
                ),
                ListTile(
                  leading: const BCIcon(BCIcons.xCircle),
                  title: Text(l10n.memberListRejectRequest),
                  onTap: () {
                    Navigator.pop(ctx);
                    _rejectKnock(member.userId);
                  },
                ),
              ],
              ListTile(
                leading: const BCIcon(BCIcons.shieldUser),
                title: Text(l10n.makeAdmin),
                onTap: () {
                  Navigator.pop(ctx);
                  _setPower(member.userId, 100);
                },
              ),
              ListTile(
                leading: const Icon(Icons.manage_accounts_outlined),
                title: Text(l10n.makeModerator),
                onTap: () {
                  Navigator.pop(ctx);
                  _setPower(member.userId, 50);
                },
              ),
              Tooltip(
                message: l10n.memberListRemoveFromTheRoom,
                child: ListTile(
                  leading: const BCIcon(BCIcons.block),
                  title: Text(l10n.memberListKick),
                  onTap: () {
                    Navigator.pop(ctx);
                    _kickUser(member.userId);
                  },
                ),
              ),
              withSemanticsId(
                MemberListIds.ignoreUser,
                ListTile(
                  key: MemberListKeys.ignoreUser,
                  leading: const BCIcon(BCIcons.block),
                  title: Text(l10n.devicesIgnoreButton),
                  onTap: () async {
                    Navigator.pop(ctx);
                    try {
                      await _backend.ignoreUser(member.userId);
                    } catch (e) {
                      if (context.mounted) showError(e);
                    }
                  },
                ),
              ),
              withSemanticsId(
                MemberListIds.unignoreUser,
                ListTile(
                  key: MemberListKeys.unignoreUser,
                  leading: const BCIcon(BCIcons.bell),
                  title: Text(l10n.memberListUnignore),
                  onTap: () async {
                    Navigator.pop(ctx);
                    try {
                      await _backend.unignoreUser(member.userId);
                    } catch (e) {
                      if (context.mounted) showError(e);
                    }
                  },
                ),
              ),
              Tooltip(
                message: l10n.memberListBanFromTheRoom,
                child: ListTile(
                  leading: const BCIcon(BCIcons.scale),
                  title: Text(l10n.memberListBan),
                  onTap: () {
                    Navigator.pop(ctx);
                    _banUser(member.userId);
                  },
                ),
              ),
              withSemanticsId(
                MemberListIds.unbanMember,
                ListTile(
                  leading: const BCIcon(BCIcons.lockOpen),
                  title: Text(l10n.memberListUnban),
                  onTap: () {
                    Navigator.pop(ctx);
                    _unbanUser(member.userId);
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}
