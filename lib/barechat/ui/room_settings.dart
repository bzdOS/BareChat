// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_ROOM_SETTINGS
// purpose: Room settings screen — name/topic/avatar/members/encryption/permissions.
// END_ROOM_SETTINGS

import 'package:barechat/barechat/ui/store_choice.dart';
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/room_location.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show RoomSettingsIds, RoomSettingsKeys;
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/dialogs.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:barechat/barechat/ui/widgets/shell_scope.dart';
import 'package:image_picker/image_picker.dart';

/// REQ-MOD-001: the list of blocked server names from a room's parsed
/// `m.room.server_acl` content [raw] (as returned by
/// `getStateEvent(roomId, 'm.room.server_acl')`) — the `deny` key, or `[]`
/// if absent/malformed/no such event exists yet. Pulled out as a pure
/// function so it's testable without a live backend.
List<String> parseAclDenyList(String? raw) {
  if (raw == null) return const [];
  try {
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final deny = data['deny'];
    if (deny is! List) return const [];
    return deny.map((e) => e.toString()).where((s) => s.isNotEmpty).toList();
  } catch (_) {
    return const [];
  }
}

/// REQ-MOD-001: `m.room.server_acl`'s `allow_ip_literals` flag from [raw] —
/// per the Matrix spec, defaults to `true` (IP-literal server names
/// allowed) when the event doesn't exist yet or the key isn't a bool.
bool parseAclAllowIpLiterals(String? raw) {
  if (raw == null) return true;
  try {
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final v = data['allow_ip_literals'];
    if (v is bool) return v;
    return true;
  } catch (_) {
    return true;
  }
}

/// REQ-MOD-001: the full `m.room.server_acl` content to send after this
/// section's Add/Remove edits [denyServers] — this UI only ever edits the
/// deny list and the (rarely touched) allow_ip_literals flag, so `allow`
/// always stays the maximally-permissive `["*"]` (narrowing it is a
/// separate, much rarer federation-allowlist use case this UI doesn't
/// attempt).
String buildAclContent(List<String> denyServers, bool allowIpLiterals) =>
    jsonEncode({
      'allow': ['*'],
      'deny': denyServers,
      'allow_ip_literals': allowIpLiterals,
    });

/// REQ-MOD-003 ("clean an entire room's messages"): a real, hard-to-misclick
/// confirmation for the bulk room-wide redact — typing [roomLabel] exactly
/// is required before the destructive button even becomes enabled, the same
/// well-established pattern GitHub uses for "delete this repository".
/// Pulled out as a top-level function (not a `BCRoomSettingsState` method)
/// so it's directly widget-testable without needing a live backend to build
/// the whole settings page around it — see room_settings_test.dart.
/// Returns true only if the user actually confirmed; false/null otherwise.
Future<bool?> showTypeRoomNameToConfirmDialog(
  BuildContext context,
  String roomLabel,
) {
  return showDialog<bool>(
    context: context,
    builder: (dialogContext) => _TypeToConfirmDialog(roomLabel: roomLabel),
  );
}

/// Content of [showTypeRoomNameToConfirmDialog], as its own `StatefulWidget`
/// (rather than a `TextEditingController` created/disposed by the enclosing
/// function around a bare `showDialog` call) specifically so its controller
/// is disposed by this widget's own `dispose()` — i.e. only once it's truly
/// unmounted. A dialog's default Material exit transition keeps its content
/// composited for a bit *after* `Navigator.pop`/the `showDialog` Future
/// already resolves (the route is removed from the stack immediately, but
/// its outgoing widget tree keeps animating out for another frame or few);
/// disposing the controller eagerly right after `await showDialog(...)`
/// raced that transition and threw "A TextEditingController was used after
/// being disposed" — caught by room_settings_test.dart's own widget tests
/// for this exact dialog, not by inspection.
class _TypeToConfirmDialog extends StatefulWidget {
  final String roomLabel;
  const _TypeToConfirmDialog({required this.roomLabel});

  @override
  State<_TypeToConfirmDialog> createState() => _TypeToConfirmDialogState();
}

class _TypeToConfirmDialogState extends State<_TypeToConfirmDialog> {
  final _ctrl = TextEditingController();
  bool _matches = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return AlertDialog(
      title: Text(l10n.roomSettingsClearMessagesQuestion),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.roomSettingsClearMessagesExplanation),
          const SizedBox(height: 16),
          Text.rich(
            TextSpan(
              text: l10n.roomSettingsTypeToConfirmPrefix,
              children: [
                TextSpan(
                  text: widget.roomLabel,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                TextSpan(text: l10n.roomSettingsTypeToConfirmSuffix),
              ],
            ),
          ),
          const SizedBox(height: 8),
          withSemanticsId(RoomSettingsIds.confirmField, TextField(
            controller: _ctrl,
            autofocus: true,
            decoration: const InputDecoration(border: OutlineInputBorder()),
            onChanged: (v) =>
                setState(() => _matches = v.trim() == widget.roomLabel),
          )),
        ],
      ),
      actions: [
        withSemanticsId(RoomSettingsIds.confirmCancel, TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.cancel),
        )),
        withSemanticsId(RoomSettingsIds.confirmClear, FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
          onPressed: _matches ? () => Navigator.pop(context, true) : null,
          child: Text(l10n.roomSettingsClearAllMessages),
        )),
      ],
    );
  }
}

class BCRoomSettings extends StatefulWidget {
  final String roomId;
  const BCRoomSettings({super.key, required this.roomId});

  @override
  BCRoomSettingsState createState() => BCRoomSettingsState();
}

class BCRoomSettingsState extends State<BCRoomSettings>
    with ErrorHandler<BCRoomSettings> {
  final BareChatBackend _backend = BareChatBackend.screen();
  final _nameCtrl = TextEditingController();
  final _topicCtrl = TextEditingController();
  final _memberSearchCtrl = TextEditingController();
  bool _loading = true;
  bool _saving = false;

  /// What the auto-save switch shows: the stored flag, and from the moment of
  /// a tap what the tap asked for.
  bool _autoSave = false;
  String? _name;
  String? _topic;
  String? _avatarUrl;
  String? _alias;
  String? _error;

  // REQ-THEME-031 (#1968): set right before we leave/forget the room
  // ourselves, so the membership-change listener below doesn't also try to
  // navigate away — that flow already does its own `context.go` on success.
  bool _selfInitiatedLeave = false;

  @override
  void initState() {
    super.initState();
    _load();
    unawaited(_loadAutoSave());
    // A refused choice is put back by the model: redraw when it does.
    AppState().addListener(_onAppState);
    // Auto-close this page if we're kicked, banned, or otherwise stop being
    // a member of the room while it's open, rather than leaving it open on
    // a room we're no longer in. The backend already notifies on every
    // sync tick (see BareChatBackend's onSync -> notifyListeners wiring),
    // which is how chat_view.dart's own "you left this room" banner reacts
    // to the same kind of membership change.
    _backend.addListener(_checkStillMember);
  }

  @override
  void dispose() {
    AppState().removeListener(_onAppState);
    _backend.removeListener(_checkStillMember);
    _nameCtrl.dispose();
    _topicCtrl.dispose();
    _memberSearchCtrl.dispose();
    super.dispose();
  }

  /// Pops back to the room list the moment a sync reports we're no longer a
  /// joined member of this room (kicked, banned, or removed by any other
  /// means) — see REQ-THEME-031 / FC #1968. No-ops once already handled
  /// (`_membership` is updated immediately below) and while a self-initiated
  /// leave/forget is in flight (that flow navigates on its own).
  void _checkStillMember() {
    if (!mounted || _selfInitiatedLeave) return;
    if (_membership != BCMembership.join) return;
    final room = _backend.rooms.where((r) => r.id == widget.roomId).firstOrNull;
    if (room == null) return;
    if (room.isEncrypted && !_isEncrypted) {
      setState(() => _isEncrypted = true);
    }
    if (room.membership == BCMembership.leave ||
        room.membership == BCMembership.ban) {
      setState(() => _membership = room.membership);
      closeChat(context);
    }
  }

  int _memberCount = 0;

  /// Set when [BareChatBackend.getMembers] failed. Without this, a failed
  /// fetch left `_memberCount` at its initial 0 and the whole members
  /// section below just disappeared (`if (_memberCount > 0)`) — indistinguishable
  /// from a room that genuinely has no other members.
  bool _membersLoadFailed = false;
  bool _membersLoading = true;
  List<BCUser> _members = const [];
  String _memberQuery = '';

  int get _pendingInviteCount => _members
      .where((m) => parseMembership(m.membership) == BCMembership.invite)
      .length;
  int? _myPower;
  bool _isEncrypted = false;
  bool _isDirect = false;
  BCMembership _membership = BCMembership.unknown;

  // REQ-MOD-001: server ACL (m.room.server_acl) — see parseAclDenyList/
  // parseAclAllowIpLiterals/buildAclContent above.
  List<String> _aclDenyServers = const [];
  bool _aclAllowIpLiterals = true;
  bool _aclSaving = false;

  String _membershipLabel(L10n l10n, BCMembership m) {
    switch (m) {
      case BCMembership.join:
        return l10n.joined;
      case BCMembership.invite:
        return l10n.invited;
      case BCMembership.leave:
        return l10n.roomSettingsMembershipLeft;
      case BCMembership.knock:
        return l10n.roomSettingsMembershipKnocked;
      case BCMembership.ban:
        return l10n.banned;
      case BCMembership.unknown:
        return l10n.userSettingsUnknown;
    }
  }

  Widget _memberAvatar(BCUser m) {
    final l10n = L10n.of(context);
    final name = m.displayName ?? m.userId;
    return Tooltip(
      message: name,
      // REQ-THEME-019: deliberately NOT converted this pass — an
      // onLongPress-only GestureDetector with no onTap at all, same as
      // message_bubble.dart's sender-name/reply-quote long-presses. InkWell's
      // keyboard Enter/Space activation only ever calls onTap, never
      // onLongPress, so swapping this for Semantics(button)/Material/InkWell
      // would make each small avatar Tab-focusable but activating it via the
      // keyboard would do nothing at all — worse than today's status quo
      // (at least a mouse/touch user can still long-press it). Wiring an
      // onTap here to the same copy-user-ID action was considered, but this
      // avatar sits inside the member-summary Row (see the GestureDetector a
      // few dozen lines below, in the build method) whose own onTap already
      // navigates to the full member list — adding a second, different tap
      // action to a small icon nested inside that larger tap target risks
      // exactly the kind of ambiguous-gesture-arena ownership this sweep is
      // trying to reduce, not add to, without a more deliberate redesign of
      // this row than a keyboard-accessibility pass should take on.
      child: GestureDetector(
        onLongPress: () {
          Clipboard.setData(ClipboardData(text: m.userId));
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(l10n.memberListUserIdCopied)));
        },
        child: BCAvatar(
          radius: 8,
          avatarUrl: m.avatarUrl,
          name: name,
          resolveMxc: _backend.resolveMxc,
        ),
      ),
    );
  }

  /// purpose: Copies a room record into the page fields; encryption seen
  /// once never reverts (getRoom() may not report it, the synced list does).
  void _applyRoom(BCRoom? room) {
    _name = room?.name;
    _topic = room?.topic;
    _avatarUrl = room?.avatarUrl;
    _alias = room?.canonicalAlias;
    _membership = room?.membership ?? BCMembership.unknown;
    _isEncrypted =
        _isEncrypted ||
        (room?.isEncrypted ?? false) ||
        _backend.rooms.any((r) => r.id == widget.roomId && r.isEncrypted);
    _isDirect = room?.isDirectChat ?? false;
    _nameCtrl.text = room?.name ?? '';
    _topicCtrl.text = room?.topic ?? '';
  }

  /// purpose: Shows the page at once from the locally synced room record
  /// (`_backend.rooms`, no network), then refreshes the fields from
  /// `getRoom` in the background; a dead homeserver cannot hold the page.
  /// Only when no local record exists does the spinner wait for `getRoom`.
  /// A `getRoom` failure after a local seed is only logged. The member list
  /// is loaded separately by [_loadMembers].
  void _onAppState() {
    if (mounted) setState(() {});
  }

  // START_ROOM_SWITCHES
  Future<void> _loadAutoSave() async {
    final on = await _backend.mediaAutoSave.isEnabled(widget.roomId);
    if (mounted) setState(() => _autoSave = on);
  }

  /// purpose: The switch moves with the finger; a refused gallery access or a
  ///   refused write turns it back.
  Future<void> _setAutoSave(bool on) async {
    setState(() => _autoSave = on);
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    var refused = false;
    final stored = await storeChoice(
      context,
      () async {
        if (!on) {
          return _backend.mediaAutoSave.setEnabled(widget.roomId, false);
        }
        refused = !await _backend.mediaAutoSave.enableWithAccess(widget.roomId);
        return true;
      },
      revert: () {
        if (mounted) setState(() => _autoSave = !on);
      },
    );
    if (!stored) return;
    if (refused) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.roomSettingsAutoSaveNoAccess)),
      );
    }
    // What is on disk is what the switch says now.
    await _loadAutoSave();
  }

  /// purpose: The direct chat mark waits for the server, the switch does not.
  Future<void> _setDirect(bool direct) {
    setState(() => _isDirect = direct);
    return storeChoice(
      context,
      () async {
        await _backend.setIsDirect(widget.roomId, direct);
        return true;
      },
      revert: () {
        if (mounted) setState(() => _isDirect = !direct);
      },
    );
  }
  // END_ROOM_SWITCHES

  Future<void> _load() async {
    final local = _backend.rooms
        .where((r) => r.id == widget.roomId)
        .firstOrNull;
    if (local != null) {
      _applyRoom(local);
      _loading = false;
    }
    unawaited(_loadMembers());
    try {
      final room = await _backend.getRoom(widget.roomId);
      if (!mounted) return;
      setState(() {
        if (room != null || local == null) _applyRoom(room);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      if (local != null) {
        debugPrint('BCRoomSettingsPage: getRoom(${widget.roomId}) failed: $e');
      } else {
        setState(() {
          _loading = false;
          _membersLoading = false;
          _error = e.toString();
        });
        return;
      }
    }
    // REQ-MOD-001: best-effort — a fetch failure (e.g. no such event yet,
    // which some backends surface as an error rather than an empty object)
    // just means "nothing blocked yet", same as parseAclDenyList's own
    // null/malformed handling.
    try {
      final raw = await _backend.getStateEvent(
        widget.roomId,
        'm.room.server_acl',
      );
      if (!mounted) return;
      setState(() {
        _aclDenyServers = parseAclDenyList(raw);
        _aclAllowIpLiterals = parseAclAllowIpLiterals(raw);
      });
    } catch (_) {}
  }

  /// purpose: Fetches the member list without blocking the page; only the
  /// members section shows [_membersLoading]. Fills `_members`,
  /// `_memberCount` and `_myPower`, or sets `_membersLoadFailed`.
  Future<void> _loadMembers() async {
    var members = <BCUser>[];
    var membersFailed = false;
    try {
      members = await _backend.getMembers(widget.roomId);
    } catch (e) {
      membersFailed = true;
      debugPrint('BCRoomSettingsPage: getMembers(${widget.roomId}) failed: $e');
    }
    if (!mounted) return;
    setState(() {
      _membersLoading = false;
      _membersLoadFailed = membersFailed;
      _memberCount = members.length;
      // REQ-ROOM-026: same power-level ordering as member_list.dart.
      _members = sortMembersByPowerLevel(members);
      _myPower = members
          .where((m) => m.userId == _backend.userId)
          .firstOrNull
          ?.powerLevel;
    });
  }

  /// REQ-MOD-001: sends the updated `m.room.server_acl` state event via the
  /// same generic `sendStateEvent` FFI call REQ-CHAT-052's custom state
  /// events already use — no dedicated ACL FFI function exists or is
  /// needed. Like every other permission-gated action in this app
  /// (kick/ban/setPowerLevel in member_list.dart), this is always offered
  /// and lets the homeserver's own power-level check (state_default,
  /// typically 50) be the real enforcement, surfacing an error if rejected.
  Future<void> _saveAcl(List<String> denyServers) async {
    final l10n = L10n.of(context);
    setState(() => _aclSaving = true);
    try {
      await _backend.sendStateEvent(
        widget.roomId,
        'm.room.server_acl',
        '',
        buildAclContent(denyServers, _aclAllowIpLiterals),
      );
      if (mounted) setState(() => _aclDenyServers = denyServers);
    } catch (e) {
      if (mounted)
        showError(e, label: l10n.roomSettingsFailedToUpdateServerAcl);
    } finally {
      if (mounted) setState(() => _aclSaving = false);
    }
  }

  Future<void> _addAclDenyServer() async {
    final l10n = L10n.of(context);
    final ctrl = TextEditingController();
    final server = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.roomSettingsBlockAServer),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'evil.example.org'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: Text(l10n.block),
          ),
        ],
      ),
    );
    ctrl.dispose();
    final trimmed = server?.trim() ?? '';
    if (trimmed.isEmpty || _aclDenyServers.contains(trimmed)) return;
    await _saveAcl([..._aclDenyServers, trimmed]);
  }

  Future<void> _removeAclDenyServer(String server) async {
    await _saveAcl(_aclDenyServers.where((s) => s != server).toList());
  }

  /// Saves the name and topic the [RoomNameTopicForm] hands over in one tap:
  /// each field only when it actually changed (an empty name is left alone —
  /// the server rejects it, and clearing a name is not this form's job), and a
  /// single "Changes saved" snackbar covers both. A failure on either field
  /// surfaces through the shared error path and leaves the form's text as
  /// typed — the user can retry without re-entering anything.
  Future<void> _saveAll(String name, String topic) async {
    final l10n = L10n.of(context);
    final trimmedName = name.trim();
    final trimmedTopic = topic.trim();
    final nameChanged = trimmedName.isNotEmpty && trimmedName != _name;
    final topicChanged = trimmedTopic != _topic;
    if (!nameChanged && !topicChanged) return;
    setState(() => _saving = true);
    try {
      if (nameChanged) {
        await _backend.setRoomName(widget.roomId, trimmedName);
      }
      if (topicChanged) {
        await _backend.setRoomTopic(widget.roomId, trimmedTopic);
      }
      if (mounted) {
        setState(() {
          if (nameChanged) _name = trimmedName;
          if (topicChanged) _topic = trimmedTopic;
          _saving = false;
        });
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.changesSaved)));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showError(e, label: l10n.failedToSaveChanges);
      }
    }
  }

  Future<void> _pickAvatar() async {
    final l10n = L10n.of(context);
    final picker = ImagePicker();
    final xFile = await picker.pickImage(source: ImageSource.gallery);
    if (xFile == null) return;

    try {
      final bytes = await xFile.readAsBytes();
      final mxcUrl = await _backend.uploadMedia(
        bytes,
        'image/jpeg',
        filename: xFile.name,
      );
      if (mxcUrl == null) throw Exception('Upload returned no URL');
      await _backend.setAvatar(widget.roomId, mxcUrl);
      if (mounted) {
        setState(() => _avatarUrl = mxcUrl);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.userSettingsAvatarUpdated)));
      }
    } catch (e) {
      if (mounted) {
        showError(e, label: l10n.roomSettingsFailedToSetAvatar);
      }
    }
  }

  Future<void> _inviteMember() async {
    final l10n = L10n.of(context);
    final invited = await showDialog<String>(
      context: context,
      builder: (ctx) => BCInputDialog(
        title: l10n.memberListInviteMember,
        label: l10n.roomSettingsUserIdExample,
      ),
    );
    if (invited == null || invited.isEmpty || !mounted) return;
    try {
      await _backend.inviteUser(widget.roomId, invited);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.memberListInvited(invited))),
        );
        _load();
      }
    } catch (e) {
      if (mounted) showError(e, label: l10n.memberListFailedToInvite);
    }
  }

  /// REQ-ROOM-004: "Open a room; select 'Add to Space'" — previously the
  /// only path to add a room to a space was the reverse direction (open the
  /// space's own browser page and pick from joined rooms, space_browser.
  /// dart's `_addRoom`). This is the room-first entry point the requirement
  /// names: pick one of the user's own joined spaces that doesn't already
  /// contain this room, then make the identical `addSpaceChild` call
  /// space_browser.dart's `_addRoom` makes. Permission is enforced
  /// server-side the same way as every other space mutation in this app
  /// (REQ-ROOM-009) — a non-manager's attempt fails with a shown error
  /// rather than being pre-filtered out of the list (that would need an
  /// extra getMembers call per joined space just to build the picker).
  Future<void> _addToSpace() async {
    final l10n = L10n.of(context);
    final spaces = spacesEligibleFor(_backend.roomsInCoreOrder, widget.roomId);
    if (spaces.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.roomSettingsNoAvailableSpaces)),
        );
      }
      return;
    }
    final spaceId = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(l10n.addToSpace),
        children: [
          for (final s in spaces)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, s.id),
              child: Text(s.displayName),
            ),
        ],
      ),
    );
    if (spaceId == null || !mounted) return;
    try {
      await _backend.addSpaceChild(spaceId, widget.roomId);
      if (mounted) {
        final space = spaces.where((s) => s.id == spaceId).firstOrNull;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l10n.roomSettingsAddedToSpace(space?.displayName ?? spaceId),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) showError(e, label: l10n.roomSettingsFailedToAddToSpace);
    }
  }

  Future<void> _leaveRoom() async {
    final l10n = L10n.of(context);
    final confirm = await confirmDialog(
      context,
      title: l10n.chatViewLeaveRoomTitle,
      message: l10n.roomSettingsLeaveRoomConfirm,
      confirmLabel: l10n.leave,
      destructive: true,
    );
    if (!confirm) return;
    _selfInitiatedLeave = true;
    try {
      await _backend.leaveRoom(widget.roomId);
      if (!mounted) return;
      closeChat(context);
    } catch (e) {
      _selfInitiatedLeave = false;
      if (mounted) {
        showError(e, label: l10n.chatViewLabelFailedToLeave);
      }
    }
  }

  /// Leave and forget a room: removes it from your room list entirely (FC #2379).
  Future<void> _forgetRoom() async {
    final l10n = L10n.of(context);
    final confirm = await confirmDialog(
      context,
      title: l10n.roomSettingsForgetRoom,
      message: _isEncrypted
          ? l10n.roomSettingsForgetRoomConfirmEncrypted
          : l10n.roomSettingsForgetRoomConfirm,
      confirmLabel: l10n.roomSettingsForget,
      destructive: true,
    );
    if (!confirm) return;
    _selfInitiatedLeave = true;
    try {
      await _backend.leaveRoom(widget.roomId);
      await _backend.forgetRoom(widget.roomId);
      if (!mounted) return;
      closeChat(context);
    } catch (e) {
      _selfInitiatedLeave = false;
      if (mounted) {
        showError(e, label: l10n.roomSettingsFailedToForget);
      }
    }
  }

  /// Enable end-to-end encryption for a room (FC #2567).
  Future<void> _enableEncryption() async {
    final l10n = L10n.of(context);
    final confirm = await confirmDialog(
      context,
      title: l10n.enableEncryption,
      message: l10n.roomSettingsEnableEncryptionConfirm,
      confirmLabel: l10n.roomSettingsEnable,
    );
    if (!confirm) return;
    try {
      await _backend.enableEncryption(widget.roomId);
      if (mounted) {
        // Server-confirmed (the call above did not throw): reflect it now.
        // A later sync reading still wins via _checkStillMember/_load.
        setState(() => _isEncrypted = true);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.roomSettingsEncryptionEnabled)),
        );
      }
    } catch (e) {
      if (mounted) {
        showError(e, label: l10n.roomSettingsFailedToEnableEncryption);
      }
    }
  }

  /// REQ-E2EE-007: a REAL local-only purge — calls into matrix-sdk's own
  /// `RoomEventCache::clear()` via BareChatBackend.clearMessageCache (see
  /// its own doc comment, and native/barechat_core/src/lib.rs's
  /// barechat_clear_message_cache). Previously this was a no-op SnackBar
  /// ("Local cache is managed automatically; there is no manual purge")
  /// because the backend had nothing wired up to actually purge — that's
  /// no longer true, so this is a real, confirmable action like the other
  /// room-mutating buttons on this page (e.g. _resetEncryptionKeys).
  /// Non-destructive to the server or to this app's ability to keep
  /// showing messages correctly: `getMessages`/loadMessages always
  /// re-fetches and re-decrypts from the homeserver regardless of this
  /// cache's state, so nothing here can make a message disappear or fail
  /// to decrypt.
  Future<void> _clearLocalCache() async {
    final l10n = L10n.of(context);
    final confirm = await confirmDialog(
      context,
      title: l10n.roomSettingsClearLocalTimelineCache,
      message: l10n.roomSettingsClearLocalCacheConfirm,
      confirmLabel: l10n.clear,
    );
    if (!confirm) return;
    try {
      await _backend.clearMessageCache(widget.roomId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.roomSettingsLocalTimelineCacheCleared)),
        );
      }
    } catch (e) {
      if (mounted) {
        showError(e, label: l10n.roomSettingsFailedToClearCache);
      }
    }
  }

  // REQ-MOD-003: "clean an entire room's messages" — see BulkRedactRunner
  // (chat_controller.dart) for the actual mechanism. Guarded so a second tap
  // can't start a second run stacked on top of the first while one is
  // already in flight against this room.
  bool _bulkRedactBusy = false;

  /// Genuinely destructive, irreversible bulk redaction of every message
  /// this account can redact across the room's ENTIRE history — gated
  /// behind a "type the room name to confirm" dialog (matching the severity
  /// of what's about to happen — the same well-established pattern GitHub
  /// uses for "delete this repository"), not a plain OK/Cancel.
  ///
  /// If this settings page is closed (navigated away from, or the user is
  /// kicked/banned mid-run — see `_checkStillMember`) while a run is in
  /// flight: the run itself is a plain async function, not tied to this
  /// widget's lifecycle, so it keeps going to completion in the background
  /// exactly as started (each `redact` call is a real, independent network
  /// round trip that nothing here could safely abort mid-request anyway).
  /// What's lost is only this screen's own progress/cancel UI — every UI
  /// step below is `mounted`-guarded, so leaving mid-run cannot crash this
  /// screen, but it does mean the only Cancel button becomes unreachable
  /// once you've navigated away. That's a deliberate, documented tradeoff
  /// rather than an oversight: silently auto-cancelling on navigation would
  /// leave the room in a half-cleared state for a user who only meant to,
  /// say, check something else in Settings and come straight back.
  Future<void> _clearAllRoomMessages() async {
    final l10n = L10n.of(context);
    if (_bulkRedactBusy) return;
    final roomLabel = (_name?.trim().isNotEmpty == true)
        ? _name!.trim()
        : (_alias?.trim().isNotEmpty == true ? _alias!.trim() : widget.roomId);

    final confirmed = await showTypeRoomNameToConfirmDialog(context, roomLabel);
    if (confirmed != true || !mounted) return;

    setState(() => _bulkRedactBusy = true);
    final progressNotifier = ValueNotifier<BulkRedactProgress?>(null);
    final cancelledNotifier = ValueNotifier<bool>(false);

    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => PopScope(
          canPop: false,
          child: AlertDialog(
            title: Text(l10n.roomSettingsClearingRoomMessages),
            content: ValueListenableBuilder<BulkRedactProgress?>(
              valueListenable: progressNotifier,
              builder: (context, p, _) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(bulkRedactStatusText(p, L10n.of(context))),
                  const SizedBox(height: 16),
                  LinearProgressIndicator(value: bulkRedactProgressFraction(p)),
                ],
              ),
            ),
            actions: [
              ValueListenableBuilder<bool>(
                valueListenable: cancelledNotifier,
                builder: (context, cancelled, _) => TextButton(
                  onPressed: cancelled
                      ? null
                      : () => cancelledNotifier.value = true,
                  child: Text(
                    cancelled ? l10n.roomSettingsCancelling : l10n.cancel,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final runner = BulkRedactRunner(
      roomId: widget.roomId,
      getMessages: _backend.getMessages,
      redact: _backend.redact,
    );
    final result = await runner.run(
      reason: l10n.roomSettingsBulkClearReason,
      isCancelled: () => cancelledNotifier.value,
      onProgress: (p) => progressNotifier.value = p,
    );

    if (mounted) {
      final navigator = Navigator.of(context, rootNavigator: true);
      if (navigator.canPop()) navigator.pop();
    }
    progressNotifier.dispose();
    cancelledNotifier.dispose();
    if (!mounted) return;
    setState(() => _bulkRedactBusy = false);
    await _showBulkRedactResultDialog(result);
  }

  Future<void> _showBulkRedactResultDialog(BulkRedactResult result) async {
    if (!mounted) return;
    final l10n = L10n.of(context);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.roomSettingsClearRoomMessages),
        content: Text(result.summaryFor(l10n)),
        actions: [
          if (result.failures.isNotEmpty)
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                _showBulkRedactFailureDetails(result.failures);
              },
              child: Text(l10n.roomSettingsViewDetails),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.ok),
          ),
        ],
      ),
    );
  }

  void _showBulkRedactFailureDetails(List<BulkRedactFailure> failures) {
    if (!mounted) return;
    final l10n = L10n.of(context);
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          l10n.roomSettingsMessagesCouldNotBeRedacted(failures.length),
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: failures.length,
            itemBuilder: (context, i) => ListTile(
              dense: true,
              title: Text(
                failures[i].eventId,
                style: const TextStyle(fontFamily: BCTokens.fontMono, fontSize: BCTokens.sizeBodySmall),
              ),
              subtitle: Text(failures[i].reason),
            ),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.close),
          ),
        ],
      ),
    );
  }

  /// Reset the room's encryption keys (FC #3105): forces a new key share.
  Future<void> _resetEncryptionKeys() async {
    final l10n = L10n.of(context);
    final confirm = await confirmDialog(
      context,
      title: l10n.roomSettingsResetEncryptionKeys,
      message: l10n.roomSettingsResetEncryptionKeysConfirm,
      confirmLabel: l10n.reset,
    );
    if (!confirm) return;
    try {
      await _backend.discardRoomKey(widget.roomId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.roomSettingsEncryptionKeysReset)),
        );
      }
    } catch (e) {
      if (mounted) {
        showError(e, label: l10n.roomSettingsFailedToResetKeys);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);

    return Scaffold(
      appBar: AppBar(
        // REQ-THEME-037 (desktop audit): the implicit back button arrived as a
        // node with an action and NO name at all -- measured [8,16][48,56],
        // actions=tap,focus, label empty -- which is invisible to a screen
        // reader and unreachable to anything that navigates by name (a
        // devctl `activate "back"` found nothing to activate). Named here with
        // the same shape the app-bar controls use, carrying its own action so
        // naming it costs nothing.
        leading: withHoverTooltip(l10n.back, Semantics(
          identifier: RoomSettingsIds.back,
          button: true,
          label: l10n.back,
          tooltip: l10n.back,
          onTap: () => Navigator.of(context).maybePop(),
          excludeSemantics: true,
          child: IconButton(
            icon: const Icon(Icons.arrow_back),
            tooltip: l10n.back,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        )),
        title: Semantics(header: true, child: Text(l10n.roomSettingsTitle)),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text(l10n.errorWithMessage(_error!)))
          : ListView(
              // REQ-THEME-037 (desktop audit, corrected): this list was
              // never unreachable -- measured, its scroll extent is 1770px
              // in a 648px viewport and one scroll action brings the last
              // button fully into view. What was wrong is that the last
              // control comes to REST exactly on the viewport edge, half
              // clipped, so it reads as cut off until you scroll. The
              // bottom padding is what lets it come fully into view.
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
              children: [
                Center(
                  child: Tooltip(
                    message: l10n.roomSettingsTapToChangeAvatar,
                    // REQ-THEME-019: converted to the established
                    // Semantics(button)/Material/InkWell pattern (see
                    // chat_view.dart's leading-avatar conversion) even
                    // though the "Change Avatar" TextButton.icon a few
                    // lines below already reaches the same _pickAvatar
                    // action — chat_view.dart's own leading avatar was
                    // converted on the same reasoning despite its room
                    // name text doing the identical thing, since each
                    // visually-tappable element gets its own reachable
                    // target rather than assuming a user tabs past the
                    // avatar straight to a button they may not expect.
                    child: Semantics(
                      button: true,
                      label: l10n.roomSettingsChangeRoomAvatar,
                      child: Material(
                        type: MaterialType.transparency,
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: _pickAvatar,
                          child: ExcludeSemantics(
                            child: BCAvatar(
                              radius: 48,
                              avatarUrl: _avatarUrl,
                              name: _name,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Center(
                  child: Text(
                    l10n.roomSettingsTapAvatarToChange,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBodySmall,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Center(
                  child: withSemanticsId(RoomSettingsIds.changeAvatar, TextButton.icon(
                    onPressed: _pickAvatar,
                    style: TextButton.styleFrom(minimumSize: const Size(64, 48)),
                    icon: const Icon(Icons.photo_library_outlined, size: 18),
                    label: Text(l10n.roomSettingsChangeAvatar),
                  )),
                ),
                const SizedBox(height: 24),
                if (_isDirect)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.person,
                          size: 14,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          l10n.chatViewDirectMessage,
                          style: TextStyle(
                            fontSize: BCTokens.sizeBodySmall,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (_isDirect) const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    l10n.roomSettingsDetails,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBody,
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    l10n.roomSettingsRoomLabel,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBodySmall,
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                RoomNameTopicForm(
                  initialName: _name ?? '',
                  initialTopic: _topic ?? '',
                  alias: _alias,
                  roomId: widget.roomId,
                  onSave: _saveAll,
                  saving: _saving,
                ),
                const SizedBox(height: 16),
                if (_alias != null && _alias!.isNotEmpty) ...[
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.alternate_email),
                    title: Text(l10n.roomSettingsCanonicalAddress),
                    subtitle: Text(
                      _alias!,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    trailing: const Icon(Icons.copy, size: 18),
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: _alias!));
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(l10n.roomSettingsAliasCopied)),
                      );
                    },
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
                    child: Text(
                      l10n.roomSettingsAliasIsPublicAddress,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
                    child: Text(
                      l10n.roomSettingsAliasIsRoomAddress,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.tag),
                  title: SelectableText(
                    l10n.roomSettingsRoomIdLabel(widget.roomId),
                    style: TextStyle(
                      fontSize: BCTokens.sizeMeta,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  // REQ-THEME-019: converted despite living inside this
                  // ListTile's own subtitle slot (the ListTile itself
                  // also has an onTap below, copying the room ID, not
                  // the alias) — unlike chat_view.dart's marked-unread
                  // pill (skipped because its outer GestureDetector and
                  // an already-focusable inner InkWell did the exact
                  // SAME action), this inner action (copy the alias) is
                  // genuinely different from the ListTile's own action
                  // and had no keyboard path at all before this change.
                  // Flutter resolves overlapping tap recognizers by
                  // depth (the innermost one wins), so this already
                  // worked "correctly" for mouse/touch — the same
                  // resolution applies unchanged whether the inner
                  // widget is a GestureDetector or, as here, an InkWell.
                  // For keyboard users, Tab traversal visits both this
                  // inner InkWell and the outer ListTile as independent
                  // focus nodes regardless of their overlapping hit
                  // regions, so each is now reachable and activates only
                  // its own onTap — verified by
                  // room_settings_keyboard_test.dart.
                  subtitle: (_alias != null && _alias!.isNotEmpty)
                      ? Semantics(
                          button: true,
                          label: l10n.chatViewRoomAliasLabel(_alias ?? ''),
                          child: Material(
                            type: MaterialType.transparency,
                            child: InkWell(
                              onTap: () {
                                Clipboard.setData(ClipboardData(text: _alias!));
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(l10n.roomSettingsAliasCopied),
                                  ),
                                );
                              },
                              child: ExcludeSemantics(
                                child: Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        l10n.roomSettingsAliasLabel(
                                          _alias ?? '',
                                        ),
                                        style: TextStyle(
                                          fontSize: BCTokens.sizeMeta,
                                          color: theme
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Icon(
                                      Icons.copy,
                                      size: 12,
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        )
                      : null,
                  trailing: const Icon(Icons.copy, size: 18),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: widget.roomId));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.chatViewRoomIdCopied)),
                    );
                  },
                ),
                // REQ-MEDIA-029 (issue #2576): browse every image/video
                // shared in this room as a grid, instead of scrolling
                // the whole timeline looking for one.
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.perm_media_outlined),
                  title: Text(l10n.mediaLibraryTitle),
                  subtitle: Text(
                    l10n.roomSettingsPhotosAndVideosShared,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBodySmall,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push(
                    roomLocation(widget.roomId, suffix: '/media'),
                  ),
                ),
                // REQ-ROOM-004: the room-first entry point for adding a
                // room to a space (space_browser.dart's own page is the
                // reverse, space-first, direction).
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.dashboard_customize_outlined),
                  title: Text(l10n.addToSpace),
                  subtitle: Text(
                    l10n.roomSettingsOrganizeIntoSpace,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBodySmall,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _addToSpace,
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.copy),
                  title: SelectableText(
                    l10n.roomSettingsRoomNameLabel(
                      _name?.isNotEmpty == true ? _name! : widget.roomId,
                    ),
                    style: TextStyle(
                      fontSize: BCTokens.sizeMeta,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  trailing: const Icon(Icons.copy, size: 18),
                  onTap: () {
                    Clipboard.setData(
                      ClipboardData(
                        text: (_name?.isNotEmpty == true)
                            ? _name!
                            : widget.roomId,
                      ),
                    );
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.chatViewRoomNameCopied)),
                    );
                  },
                ),
                const SizedBox(height: 4),
                if (_membersLoading)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(0, 16, 0, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: SizedBox(
                        key: ValueKey('members-loading'),
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  ),
                if (_membersLoadFailed)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(0, 16, 0, 4),
                    child: Text(
                      l10n.roomSettingsMembersUnavailableMessage,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                if (_memberCount > 0) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(0, 16, 0, 4),
                    child: Tooltip(
                      message: l10n.roomSettingsPeopleWithAccess,
                      child: Text(
                        l10n.memberListMembersCount(_memberCount),
                        style: TextStyle(
                          fontSize: BCTokens.sizeBody,
                          fontWeight: FontWeight.w600,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      l10n.roomSettingsMembersAreThePeople,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  withContainerSemanticsId(RoomSettingsIds.memberSearch, TextField(
                    controller: _memberSearchCtrl,
                    decoration: InputDecoration(
                      labelText: l10n.roomSettingsSearchMembers,
                      hintText: l10n.roomSettingsSearchMembersHint,
                      border: const OutlineInputBorder(),
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: _memberQuery.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear),
                              tooltip: l10n.clearSearch,
                              onPressed: () {
                                _memberSearchCtrl.clear();
                                setState(() => _memberQuery = '');
                                FocusScope.of(context).unfocus();
                              },
                            )
                          : null,
                    ),
                    onChanged: (v) => setState(() => _memberQuery = v),
                  )),
                  Padding(
                    padding: const EdgeInsets.only(top: 2, bottom: 4),
                    child: Text(
                      l10n.roomSettingsSearchFindsByNameOrId,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  // REQ-THEME-019: converted to the established
                  // Semantics(button)/Material/InkWell pattern. This Row
                  // nests _memberAvatar's own onLongPress-only
                  // GestureDetectors (deliberately left unconverted —
                  // see that method's own comment), but those coexist
                  // fine here: a tap recognizer (this InkWell) and a
                  // long-press recognizer (each avatar's) resolve
                  // independently in the gesture arena regardless of
                  // whether the outer one is a GestureDetector or an
                  // InkWell, and Enter/Space activation of this new
                  // focus target only ever calls this onTap, never
                  // reaching into the nested avatars' long-press
                  // handlers.
                  Semantics(
                    button: true,
                    label: l10n.roomSettingsMembersOpenList(_memberCount),
                    child: Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        onTap: () => context.push(
                          roomLocation(widget.roomId, suffix: '/members'),
                        ),
                        child: ExcludeSemantics(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.people_outline, size: 16),
                              const SizedBox(width: 6),
                              if (_memberQuery.trim().isNotEmpty)
                                Builder(
                                  builder: (context) {
                                    final query = _memberQuery
                                        .trim()
                                        .toLowerCase();
                                    final filtered = _members
                                        .where(
                                          (m) =>
                                              (m.displayName
                                                      ?.toLowerCase()
                                                      .contains(query) ??
                                                  false) ||
                                              m.userId.toLowerCase().contains(
                                                query,
                                              ),
                                        )
                                        .toList();
                                    return Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (filtered.isNotEmpty) ...[
                                          ...filtered
                                              .take(3)
                                              .map(
                                                (m) => Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                        right: 2,
                                                      ),
                                                  child: _memberAvatar(m),
                                                ),
                                              ),
                                          const SizedBox(width: 4),
                                        ],
                                        Text(
                                          l10n.roomSettingsFilteredOfTotalMembers(
                                            filtered.length,
                                            _memberCount,
                                          ),
                                          style: TextStyle(
                                            fontSize: BCTokens.sizeBodySmall,
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    );
                                  },
                                )
                              else if (_members.isNotEmpty) ...[
                                ..._members
                                    .take(3)
                                    .map(
                                      (m) => Padding(
                                        padding: const EdgeInsets.only(
                                          right: 2,
                                        ),
                                        child: _memberAvatar(m),
                                      ),
                                    ),
                                const SizedBox(width: 4),
                                Tooltip(
                                  message: l10n.chatViewPeopleInRoomTooltip,
                                  child: Text(
                                    l10n.roomDirectoryMembersOnly(
                                      _memberCount.toString(),
                                    ),
                                    style: TextStyle(
                                      fontSize: BCTokens.sizeBodySmall,
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(width: 2),
                              Icon(
                                Icons.chevron_right,
                                size: 16,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 2, bottom: 4),
                    child: Text(
                      l10n.roomSettingsTipLongPressAvatar,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (_pendingInviteCount > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        l10n.roomSettingsPendingInvitesCount(
                          _pendingInviteCount,
                        ),
                        style: TextStyle(
                          fontSize: BCTokens.sizeBodySmall,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
                if (_myPower != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Tooltip(
                      message: l10n.roomSettingsYourPermissionLevel,
                      child: Text(
                        _myPower! >= 100
                            ? l10n.roomSettingsYourRoleAdmin
                            : _myPower! >= 50
                            ? l10n.roomSettingsYourRoleModerator
                            : l10n.roomSettingsYourRoleMember,
                        style: TextStyle(
                          fontSize: BCTokens.sizeBodySmall,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    l10n.roomSettingsModerationToolsInMembersList,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBodySmall,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Tooltip(
                    message: l10n.roomSettingsPermissionsInThisRoom,
                    child: Text(
                      l10n.roomSettingsRolesControlWhatMembersCanDo,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                if (_membership != BCMembership.unknown)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Tooltip(
                      message: l10n.roomSettingsYourMembershipStatus,
                      child: Text(
                        l10n.roomSettingsMembershipLabel(
                          _membershipLabel(l10n, _membership),
                        ),
                        style: TextStyle(
                          fontSize: BCTokens.sizeBodySmall,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                Tooltip(
                  message: l10n.roomSettingsInviteByUserId,
                  child: withSemanticsId(RoomSettingsIds.inviteMember, OutlinedButton.icon(
                    onPressed: _inviteMember,
                    icon: const Icon(Icons.person_add),
                    label: Text(l10n.memberListInviteMember),
                  )),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    l10n.roomSettingsInviteUsingMatrixId,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBodySmall,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    l10n.roomSettingsInvitesSendNotification,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBodySmall,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Tooltip(
                  message: l10n.roomSettingsCopyInviteLink,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      final link =
                          'https://matrix.to/#/${_alias ?? widget.roomId}';
                      Clipboard.setData(ClipboardData(text: link));
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(l10n.roomSettingsInviteLinkCopied),
                        ),
                      );
                    },
                    icon: const Icon(Icons.link),
                    label: Text(l10n.roomSettingsCopyInviteLink),
                  ),
                ),
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: SelectableText(
                    'https://matrix.to/#/${_alias ?? widget.roomId}',
                    style: TextStyle(
                      fontSize: BCTokens.sizeBodySmall,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    l10n.roomSettingsShareLinkToInvite,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBodySmall,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                withSemanticsId(RoomSettingsIds.isDirect, SwitchListTile(
                  title: Text(l10n.chatViewDirectMessage),
                  subtitle: Text(l10n.roomSettingsMarkAsOneToOneChat),
                  value: _isDirect,
                  onChanged: _setDirect,
                )),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 16, 0, 4),
                  child: Text(
                    l10n.notifications,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBody,
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ),
                withSemanticsId(RoomSettingsIds.mentionsOnly, SwitchListTile(
                  title: Text(l10n.chatViewMentionsOnlyItem),
                  subtitle: Text(l10n.roomSettingsNotifyOnlyWhenMentioned),
                  value: AppState().isMentionsOnly(widget.roomId),
                  onChanged: (v) {
                    storeChoice(
                      context,
                      () => AppState().setMentionsOnly(widget.roomId, v),
                    );
                  },
                )),
                withSemanticsId(RoomSettingsIds.autoSaveMedia, SwitchListTile(
                  key: RoomSettingsKeys.autoSaveMedia,
                  title: Text(l10n.roomSettingsAutoSaveMedia),
                  subtitle: Text(l10n.roomSettingsAutoSaveMediaSubtitle),
                  value: _autoSave,
                  onChanged: _setAutoSave,
                )),
                withSemanticsId(RoomSettingsIds.muted, SwitchListTile(
                  title: Text(l10n.roomSettingsNotificationsMuted),
                  subtitle: Text(l10n.roomSettingsSilenceNotificationsForRoom),
                  value: AppState().isMuted(widget.roomId),
                  onChanged: (v) {
                    storeChoice(
                      context,
                      () => AppState().setMuted(widget.roomId, v),
                    );
                  },
                )),
                ListTile(
                  title: Text(l10n.notificationSound),
                  subtitle: Text(l10n.roomSettingsOverridesAppWideDefault),
                  trailing: DropdownButton<String>(
                    value: AppState().roomSound(widget.roomId).isEmpty
                        ? 'inherit'
                        : AppState().roomSound(widget.roomId),
                    items: [
                      DropdownMenuItem(
                        value: 'inherit',
                        child: Text(l10n.roomSettingsAppDefault),
                      ),
                      DropdownMenuItem(
                        value: 'default',
                        child: Text(l10n.roomSettingsDefaultSound),
                      ),
                      // REQ-PUSH-017: a real distinct tone (same asset
                      // as the app-wide "Chime" option in Notification
                      // settings) so a room's override is actually
                      // audibly different from the platform default,
                      // not just a second label for it.
                      DropdownMenuItem(
                        value: 'chime',
                        child: Text(l10n.notificationSoundChime),
                      ),
                      DropdownMenuItem(
                        value: 'silent',
                        child: Text(l10n.notificationSoundSilent),
                      ),
                    ],
                    onChanged: (v) {
                      if (v == null) return;
                      storeChoice(context, () => AppState().setRoomSound(
                        widget.roomId,
                        v == 'inherit' ? '' : v,
                      ));
                      setState(() {});
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(
                    l10n.roomSettingsNotificationSettingsStoredOnDevice,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBodySmall,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 16, 0, 4),
                  child: Text(
                    l10n.security,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBody,
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Tooltip(
                    message: l10n.roomSettingsEndToEndEncryptionTooltip,
                    child: Text(
                      l10n.encryption,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        fontWeight: FontWeight.w600,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                if (_isEncrypted)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    l10n.roomSettingsEncryptionProtectsContent,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBodySmall,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (_isEncrypted)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    l10n.roomSettingsEncryptionProtectsAllMessages,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBodySmall,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (_isEncrypted)
                  ListTile(
                    leading: Tooltip(
                      message: l10n.roomSettingsEndToEndEncrypted,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.shield, color: BCPalette.of(context).acc),
                          const SizedBox(width: 6),
                          Icon(Icons.lock, color: BCPalette.of(context).acc),
                        ],
                      ),
                    ),
                    title: Text(l10n.roomSettingsEndToEndEncrypted),
                    subtitle: Text(
                      _memberCount > 0
                          ? l10n.roomSettingsMessagesEncryptedVerifySessions(
                              _memberCount,
                            )
                          : l10n.roomSettingsMessagesAreEndToEndEncrypted,
                    ),
                  ),
                if (_isEncrypted)
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 4),
                    child: Text(
                      l10n.roomSettingsThisRoomIsEncrypted,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                if (_isEncrypted)
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 4),
                    child: Text(
                      l10n.roomSettingsOnlyVerifiedDevicesCanRead,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                if (_isEncrypted)
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 4),
                    child: Text(
                      l10n.roomSettingsServerSeesReactionsAndLinks,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  )
                else ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      l10n.roomSettingsNotEncryptedAnyoneCanRead,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Tooltip(
                    message: l10n.roomSettingsEncryptionCannotBeTurnedOff,
                    child: withSemanticsId(RoomSettingsIds.enableEncryption, OutlinedButton.icon(
                      onPressed: _enableEncryption,
                      icon: const Icon(Icons.lock_outline),
                      label: Text(l10n.enableEncryption),
                    )),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 8, bottom: 4),
                    child: Text(
                      l10n.roomSettingsEncryptionIsPermanent,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
                if (_isEncrypted) ...[
                  const SizedBox(height: 8),
                  withSemanticsId(RoomSettingsIds.resetEncryptionKeys, OutlinedButton.icon(
                    onPressed: _resetEncryptionKeys,
                    icon: const Icon(Icons.key_off_outlined),
                    label: Text(l10n.roomSettingsResetEncryptionKeys),
                  )),
                ],
                const SizedBox(height: 8),
                // REQ-MOD-001: "configure server ACL rules to block a
                // server" — previously entirely unimplemented (no UI,
                // no FFI function sent/read m.room.server_acl anywhere).
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.dns_outlined),
                  title: Text(l10n.roomSettingsServerAcl),
                  subtitle: Text(
                    _aclDenyServers.isEmpty
                        ? l10n.roomSettingsNoServersBlocked
                        : l10n.roomSettingsServersBlockedCount(
                            _aclDenyServers.length,
                          ),
                  ),
                  trailing: withSemanticsIdAndTooltip(RoomSettingsIds.aclAdd, l10n.roomSettingsBlockAServer, IconButton(
                    icon: const Icon(Icons.add),
                    tooltip: l10n.roomSettingsBlockAServer,
                    onPressed: _aclSaving ? null : _addAclDenyServer,
                  )),
                ),
                for (final server in _aclDenyServers)
                  ListTile(
                    contentPadding: const EdgeInsets.only(left: 16),
                    dense: true,
                    leading: const Icon(Icons.block, size: 18),
                    title: Text(server),
                    trailing: IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      tooltip: l10n.roomSettingsUnblock,
                      onPressed: _aclSaving
                          ? null
                          : () => _removeAclDenyServer(server),
                    ),
                  ),
                if (_aclDenyServers.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 4),
                    child: Text(
                      l10n.roomSettingsBlockedServersExplanation,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                withSemanticsId(RoomSettingsIds.clearLocalCache, ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.cleaning_services_outlined),
                  title: Text(l10n.roomSettingsClearLocalTimelineCache),
                  subtitle: Text(l10n.roomSettingsRemovesCachedMessages),
                  onTap: _clearLocalCache,
                )),
                const SizedBox(height: 8),
                // REQ-MOD-003: real, server-side, room-wide redaction —
                // unlike the local-only cache clear above. Always
                // offered (like every other permission-gated action in
                // this app — ACL/kick/ban/single-message redact): only
                // messages this account actually has `redact` power
                // over will be removed, and the honest partial-failure
                // summary after the run says exactly how many and why
                // for the rest, rather than pre-filtering the option out
                // for a plain member.
                withSemanticsId(RoomSettingsIds.clearAllMessages, ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.delete_sweep_outlined,
                    color: theme.colorScheme.error,
                  ),
                  title: Text(
                    l10n.roomSettingsClearEntireRoomMessages,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                  subtitle: Text(
                    l10n.roomSettingsClearEntireRoomMessagesSubtitle,
                  ),
                  onTap: _bulkRedactBusy ? null : _clearAllRoomMessages,
                  trailing: _bulkRedactBusy
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : null,
                )),
                const SizedBox(height: 8),
                Tooltip(
                  message: l10n.commandHint_leave,
                  child: withSemanticsId(RoomSettingsIds.leaveRoom, OutlinedButton.icon(
                    onPressed: _leaveRoom,
                    icon: const Icon(Icons.exit_to_app),
                    label: Text(l10n.chatViewLeaveRoomTitle),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: theme.colorScheme.error,
                    ),
                  )),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Tooltip(
                    message: l10n.roomSettingsCanRejoinLaterIfPublic,
                    child: Text(
                      l10n.roomSettingsLeavingRemovesFromList,
                      style: TextStyle(
                        fontSize: BCTokens.sizeBodySmall,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                withSemanticsId(RoomSettingsIds.forgetRoom, OutlinedButton.icon(
                  onPressed: _forgetRoom,
                  icon: const Icon(Icons.delete_forever_outlined),
                  label: Text(l10n.roomSettingsForgetRoom),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: theme.colorScheme.error,
                  ),
                )),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    l10n.roomSettingsForgetRoomRemovesFromList,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBodySmall,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

/// Name + topic in one form with a single save.
///
/// Target state for the room-settings save-form cleanup: one save button per
/// screen instead of one per field, each counter inside its own field, and
/// every icon button carrying a real semantics label (not just a tooltip)
/// so the accessibility tree names it.
class RoomNameTopicForm extends StatefulWidget {
  final String initialName;
  final String initialTopic;
  final String? alias;
  final String roomId;
  final Future<void> Function(String name, String topic) onSave;
  final bool saving;

  const RoomNameTopicForm({
    super.key,
    required this.initialName,
    required this.initialTopic,
    required this.alias,
    required this.roomId,
    required this.onSave,
    required this.saving,
  });

  @override
  State<RoomNameTopicForm> createState() => RoomNameTopicFormState();
}

class RoomNameTopicFormState extends State<RoomNameTopicForm> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _topicCtrl;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.initialName);
    _topicCtrl = TextEditingController(text: widget.initialTopic);
  }

  @override
  void didUpdateWidget(covariant RoomNameTopicForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialName != oldWidget.initialName &&
        _nameCtrl.text != widget.initialName) {
      _nameCtrl.text = widget.initialName;
    }
    if (widget.initialTopic != oldWidget.initialTopic &&
        _topicCtrl.text != widget.initialTopic) {
      _topicCtrl.text = widget.initialTopic;
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _topicCtrl.dispose();
    super.dispose();
  }

  bool get _dirty =>
      _nameCtrl.text.trim() != widget.initialName.trim() ||
      _topicCtrl.text.trim() != widget.initialTopic.trim();

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Each Tooltip is an OverlayPortal whose child Semantics carries a
        // traversalParentIdentifier; two siblings with no boundary of their
        // own merge into one node and only one identifier survives, so the
        // hovered one's overlay node is sent with no parent listing it and the
        // engine's AXTree rejects the update (UIA tree collapses on Windows).
        // container: true keeps one node per Tooltip.
        Semantics(
          container: true,
          child: Tooltip(
            message: l10n.roomSettingsNameShownInRoomList,
            child: withSemanticsId(RoomSettingsIds.nameField, TextField(
              controller: _nameCtrl,
              decoration: InputDecoration(
                labelText: l10n.roomSettingsRoomName,
                border: const OutlineInputBorder(),
                // Counter inside the field, not a separate line below it.
                suffixText: '${_nameCtrl.text.length}/255',
              ),
              textInputAction: TextInputAction.done,
              inputFormatters: [LengthLimitingTextInputFormatter(255)],
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) {
                if (!widget.saving && _dirty) {
                  widget.onSave(_nameCtrl.text, _topicCtrl.text);
                }
              },
            )),
          ),
        ),
        const SizedBox(height: 8),
        // Its own node, as the name field's Tooltip above.
        Semantics(
          container: true,
          child: Tooltip(
            message: l10n.roomSettingsWhatThisRoomIsAbout,
            child: withSemanticsId(RoomSettingsIds.topicField, TextField(
              controller: _topicCtrl,
              decoration: InputDecoration(
                labelText: l10n.roomSettingsTopicLabel,
                hintText: l10n.roomSettingsAddATopic,
                border: const OutlineInputBorder(),
                // Counter inside the field, not a separate line below it.
                suffixText: '${_topicCtrl.text.length}/255',
              ),
              maxLines: 3,
              inputFormatters: [LengthLimitingTextInputFormatter(255)],
              onChanged: (_) => setState(() {}),
            )),
          ),
        ),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerRight,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Every icon below carries a Semantics label identical to its
              // tooltip: a tooltip alone leaves the node "tooltip-only"
              // (announced but not findable by label), an unlabeled icon
              // leaves it invisible to a screen reader entirely.
              withHoverTooltip(l10n.roomSettingsCopyTheRoomName, Semantics(
                identifier: RoomSettingsIds.copyRoomName,
                button: true,
                label: l10n.roomSettingsCopyTheRoomName,
                excludeSemantics: true,
                child: IconButton(
                  tooltip: l10n.roomSettingsCopyTheRoomName,
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: _nameCtrl.text));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.chatViewRoomNameCopied)),
                    );
                  },
                  icon: const Icon(Icons.copy),
                ),
              )),
              const SizedBox(width: 4),
              withHoverTooltip(l10n.chatViewShortcutCopyRoomId, Semantics(
                identifier: RoomSettingsIds.copyRoomId,
                button: true,
                label: l10n.chatViewShortcutCopyRoomId,
                excludeSemantics: true,
                child: IconButton(
                  tooltip: l10n.chatViewShortcutCopyRoomId,
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: widget.roomId));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.chatViewRoomIdCopied)),
                    );
                  },
                  icon: const Icon(Icons.tag),
                ),
              )),
              const SizedBox(width: 4),
              withHoverTooltip(l10n.chatViewCopyTopic, Semantics(
                identifier: RoomSettingsIds.copyTopic,
                button: true,
                label: l10n.chatViewCopyTopic,
                excludeSemantics: true,
                child: IconButton(
                  tooltip: l10n.chatViewCopyTopic,
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: _topicCtrl.text));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.chatViewTopicCopied)),
                    );
                  },
                  icon: const Icon(Icons.copy),
                ),
              )),
              const SizedBox(width: 4),
              Tooltip(
                message: l10n.save,
                child: withSemanticsId(RoomSettingsIds.saveNameTopic, FilledButton.tonal(
                  onPressed: widget.saving || !_dirty
                      ? null
                      : () => widget.onSave(_nameCtrl.text, _topicCtrl.text),
                  child: widget.saving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(l10n.save),
                )),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
