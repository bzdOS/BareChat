// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_ROOM_USECASE
/// purpose: Business logic for room operations — send, edit, reply, react, delete.
/// Extracted from chat_view.dart to separate presentation from logic.
/// Each method returns a result or throws; UI layer handles display.
// END_ROOM_USECASE
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';

/// purpose: Pure logic layer for room operations.
/// Depends only on the [MatrixBackend] contract (inversion of dependencies),
/// holds no UI state.
class RoomUseCase {
  final MatrixBackend _backend;
  RoomUseCase(this._backend);

  /// purpose: Send a reply to an event. Returns event_id or null.
  /// [mentionsJson] (REQ-CHAT-045): see [MatrixBackend.sendReply].
  Future<String?> sendReply(
    String roomId,
    String replyToId,
    String text, {
    String? mentionsJson,
  }) => _backend.sendReply(roomId, replyToId, text, mentionsJson: mentionsJson);

  /// purpose: Edit an event's text. Returns event_id or null. [msgtype]
  /// preserves the original event's type (REQ-CHAT-011) so re-editing an
  /// emote/notice doesn't silently become plain text. [mentionsJson]
  /// (REQ-CHAT-045), [originalContentJson] (REQ-MEDIA-044): see
  /// [MatrixBackend.sendEdit].
  Future<String?> sendEdit(
    String roomId,
    String editEventId,
    String newText, {
    String msgtype = 'm.text',
    String? mentionsJson,
    String? originalContentJson,
  }) => _backend.sendEdit(
    roomId,
    editEventId,
    newText,
    msgtype: msgtype,
    mentionsJson: mentionsJson,
    originalContentJson: originalContentJson,
  );

  /// purpose: React to an event with an emoji.
  Future<void> sendReaction(String roomId, String eventId, String reaction) =>
      _backend.sendReaction(roomId, eventId, reaction);

  /// purpose: Redact (delete) an event.
  Future<void> redact(String roomId, String eventId, {String? reason}) =>
      _backend.redact(roomId, eventId, reason: reason);

  /// purpose: Upload media bytes and return the mxc:// URL.
  Future<String?> uploadMedia(
    List<int> bytes,
    String mimeType, {
    String? filename,
  }) => _backend.uploadMedia(bytes, mimeType, filename: filename);

  /// purpose: Load a page of timeline messages.
  Future<BCMessagesResult> loadMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) => _backend.getMessages(roomId, from: from, limit: limit);

  /// purpose: Get a single room's metadata.
  Future<BCRoom?> getRoom(String roomId) => _backend.getRoom(roomId);

  /// purpose: List a room's members.
  Future<List<BCUser>> getMembers(String roomId) => _backend.getMembers(roomId);

  /// purpose: List a room's members from the local store only (no request).
  Future<List<BCUser>> getMembersLocal(String roomId) =>
      roomMembersLocal(_backend, roomId);

  /// REQ-FIND-011 (#1574): search the homeserver's user directory by
  /// display name/user id, to find someone to start a DM with.
  Future<List<BCUser>> searchUserDirectory(String query, {int limit = 10}) =>
      _backend.searchUserDirectory(query, limit: limit);

  /// purpose: Send a read receipt.
  Future<void> markRead(String roomId, String eventId) =>
      _backend.markRead(roomId, eventId);

  /// purpose: Send or clear the typing indicator.
  Future<void> setTyping(String roomId, bool typing) =>
      _backend.setTyping(roomId, typing);

  /// purpose: Get devices for a user (E2EE).
  Future<List<BCDevice>> getDevices(String userId) =>
      _backend.getDevices(userId);

  /// purpose: Room management operations.
  Future<void> leaveRoom(String roomId) => _backend.leaveRoom(roomId);
  Future<void> joinRoom(String roomIdOrAlias, {List<String> via = const []}) =>
      via.isEmpty
          ? _backend.joinRoom(roomIdOrAlias)
          : _backend.joinRoom(roomIdOrAlias, via: via);
  Future<void> inviteUser(String roomId, String userId) =>
      _backend.inviteUser(roomId, userId);
  Future<void> kickUser(String roomId, String userId, {String? reason}) =>
      _backend.kickUser(roomId, userId, reason: reason);
  Future<void> banUser(String roomId, String userId, {String? reason}) =>
      _backend.banUser(roomId, userId, reason: reason);
  Future<void> unbanUser(String roomId, String userId) =>
      _backend.unbanUser(roomId, userId);
  Future<void> setRoomName(String roomId, String name) =>
      _backend.setRoomName(roomId, name);
  Future<void> setRoomTopic(String roomId, String topic) =>
      _backend.setRoomTopic(roomId, topic);

  /// purpose: User profile operations.
  Future<String> getOwnDisplayName() => _backend.getOwnDisplayName();
  Future<String> getOwnAvatarUrl() => _backend.getOwnAvatarUrl();
  Future<void> setDisplayName(String name) => _backend.setDisplayName(name);
  Future<void> setOwnAvatar(String mxcUrl) => _backend.setOwnAvatar(mxcUrl);
}
