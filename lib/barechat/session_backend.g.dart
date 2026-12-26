// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Written by scripts/gen_session_backend.dart from barechat_backend.dart.
// ignore_for_file: unused_import, invalid_use_of_visible_for_testing_member

import 'dart:async';
import 'package:barechat/barechat/app/outgoing_files.dart';
import 'package:barechat/barechat/domain/keeps_media.dart';
import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/session_backend.g.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'dart:convert';
import 'dart:io';
import 'package:barechat/barechat/app/account_record.dart';
import 'package:barechat/barechat/app/restore_log.dart';
import 'package:barechat/barechat/app/recovery_key_keeper.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/backend/room_core_order.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/diag_trace.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/temp_cleanup.dart';
import 'package:barechat/barechat/features/outgoing_preview.dart';
import 'package:barechat/barechat/features/media_autosave.dart';
import 'package:barechat/barechat/features/media_request.dart';
import 'package:barechat/barechat/domain/sends_once.dart';
import 'package:barechat/barechat/domain/sync_core_state.dart';
import 'package:barechat/barechat/domain/auth_usecase.dart';
import 'package:barechat/barechat/domain/core_log_source.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_usecase.dart';
import 'package:barechat/barechat/domain/space_usecase.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/features/conversation_shortcuts.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/barechat_backend.dart';

/// The facade as one screen holds it: bound to the account bound when the
/// screen was opened. Once that account's core is released, a call that acts
/// or waits fails with [SessionClosedError] instead of running as whoever is
/// signed in now.
class SessionBackend implements BareChatBackend {
  SessionBackend(this._real) : _session = _real.session;

  @override
  void addListener(VoidCallback listener) => _real.addListener(listener);
  @override
  void removeListener(VoidCallback listener) => _real.removeListener(listener);
  @override
  bool get hasListeners => throw UnsupportedError('a screen does not ask this');
  @override
  void notifyListeners() => throw UnsupportedError('a screen does not notify');

  final BareChatBackend _real;
  final int _session;

  void _own() {
    if (_real.session != _session) throw const SessionClosedError();
  }

  @override
  int get session => _real.session;

  @override
  void Function(NotificationResponse)? get notificationResponseHandler =>
      _real.notificationResponseHandler;

  @override
  set notificationResponseHandler(void Function(NotificationResponse)? value) =>
      _real.notificationResponseHandler = value;

  @override
  List<CoreLogLine> pollCoreLog(int afterSeq) => _real.pollCoreLog(afterSeq);

  @override
  MatrixBackend get backend {
    _own();
    return _real.backend;
  }

  @override
  bool get isAvailable => _real.isAvailable;

  @override
  bool get isInitialized => _real.isInitialized;

  @override
  bool get isLoggedIn => _real.isLoggedIn;

  @override
  String? get userId => _real.userId;

  @override
  String? get homeserver => _real.homeserver;

  @override
  String? get dbPath => _real.dbPath;

  @override
  Stream<BCSyncResult> get onSync => _real.onSync;

  @override
  bool get hasSynced => _real.hasSynced;

  @override
  bool get roomsListed => _real.roomsListed;

  @override
  bool get syncFailing => _real.syncFailing;

  @override
  MediaAutoSave get mediaAutoSave => _real.mediaAutoSave;

  @override
  Stream<String> get onSyncError => _real.onSyncError;

  @override
  Stream<BCSessionEnd> get onSessionEnded => _real.onSessionEnded;

  @override
  Stream<BCCallSignal> get onCallSignal => _real.onCallSignal;

  @override
  List<BCRoom> get rooms => _real.rooms;

  @override
  List<BCRoom> get roomsInCoreOrder => _real.roomsInCoreOrder;

  @override
  List<BCRoom> get roomsToPostInCoreOrder => _real.roomsToPostInCoreOrder;

  @override
  List<BCRoom> topLevelSpacesOf(List<BCRoom> list) =>
      _real.topLevelSpacesOf(list);

  @override
  RoomStore get syncStoreForTest => _real.syncStoreForTest;

  @override
  StoreKeyService get storeKeys => _real.storeKeys;

  @override
  set storeKeys(StoreKeyService value) => _real.storeKeys = value;

  @override
  Duration get storeKeyTimeout => _real.storeKeyTimeout;

  @override
  set storeKeyTimeout(Duration value) => _real.storeKeyTimeout = value;

  @override
  RecoveryKeyKeeper get recoveryKeys => _real.recoveryKeys;

  @override
  set recoveryKeys(RecoveryKeyKeeper value) => _real.recoveryKeys = value;

  @override
  Future<bool> keepRecoveryKey(String key, {String? path}) async {
    _own();
    return _real.keepRecoveryKey(key, path: path);
  }

  @override
  Future<String?> unsavedRecoveryKey() async {
    _own();
    return _real.unsavedRecoveryKey();
  }

  @override
  Future<bool> forgetRecoveryKey({String? path}) async {
    _own();
    return _real.forgetRecoveryKey(path: path);
  }

  @override
  bool get openSignedOutStoreBeside => _real.openSignedOutStoreBeside;

  @override
  set openSignedOutStoreBeside(bool value) =>
      _real.openSignedOutStoreBeside = value;

  @override
  Future<void> get storeReady => _real.storeReady;

  @override
  Future<void> init({String? dbPath}) async {
    _own();
    return _real.init(dbPath: dbPath);
  }

  @override
  List<CoreLogLine> Function(int afterSeq)? get coreLogReader =>
      _real.coreLogReader;

  @override
  set coreLogReader(List<CoreLogLine> Function(int afterSeq)? value) =>
      _real.coreLogReader = value;

  @override
  Future<void> login(String hs, String user, String password) async {
    _own();
    return _real.login(hs, user, password);
  }

  @override
  Future<void> register(
    String hs,
    String user,
    String password, {
    String? displayName,
  }) async {
    _own();
    return _real.register(hs, user, password, displayName: displayName);
  }

  @override
  Future<void> wipeStore() async {
    _own();
    return _real.wipeStore();
  }

  @override
  Future<void> logout() async {
    _own();
    return _real.logout();
  }

  @override
  Future<bool> signOut() async {
    _own();
    return _real.signOut();
  }

  @override
  Future<void> changePassword(String oldPassword, String newPassword) async {
    _own();
    return _real.changePassword(oldPassword, newPassword);
  }

  @override
  Future<void> deactivateAccount(String password) async {
    _own();
    return _real.deactivateAccount(password);
  }

  @override
  Future<DeactivateUiaInfo> deactivateAccountUiaInfo() async {
    _own();
    return _real.deactivateAccountUiaInfo();
  }

  @override
  Future<void> deactivateAccountWithAuth(Map<String, dynamic> authData) async {
    _own();
    return _real.deactivateAccountWithAuth(authData);
  }

  @override
  Future<void> refreshAccessToken() async {
    _own();
    return _real.refreshAccessToken();
  }

  @override
  Future<String> exportSession(String passphrase, String path) async {
    _own();
    return _real.exportSession(passphrase, path);
  }

  @override
  Future<String> importSession(
    String dbPath,
    String exportJson,
    String passphrase,
  ) async {
    _own();
    return _real.importSession(dbPath, exportJson, passphrase);
  }

  @override
  Future<void> registerWithAuth(
    String hs,
    String user,
    String password,
    Map<String, dynamic> authData,
  ) async {
    _own();
    return _real.registerWithAuth(hs, user, password, authData);
  }

  @override
  Future<void> loginWithToken(String hs, String loginToken) async {
    _own();
    return _real.loginWithToken(hs, loginToken);
  }

  @override
  Future<void> loginWithAccessToken(
    String hs,
    String userId,
    String deviceId,
    String accessToken,
  ) async {
    _own();
    return _real.loginWithAccessToken(hs, userId, deviceId, accessToken);
  }

  @override
  Future<String> discoverHomeserver(String input) async {
    _own();
    return _real.discoverHomeserver(input);
  }

  @override
  Future<Map<String, String>> requestPasswordReset(
    String hs,
    String email,
  ) async {
    _own();
    return _real.requestPasswordReset(hs, email);
  }

  @override
  Future<Map<String, String>> resendPasswordReset(
    String hs,
    String email,
    String clientSecret,
    int sendAttempt,
  ) async {
    _own();
    return _real.resendPasswordReset(hs, email, clientSecret, sendAttempt);
  }

  @override
  Future<void> confirmPasswordReset(
    String hs,
    String sid,
    String clientSecret,
    String newPassword,
  ) async {
    _own();
    return _real.confirmPasswordReset(hs, sid, clientSecret, newPassword);
  }

  @override
  Future<Map<String, String>> requestRegistrationTokenEmail(
    String hs,
    String email,
    int sendAttempt,
  ) async {
    _own();
    return _real.requestRegistrationTokenEmail(hs, email, sendAttempt);
  }

  @override
  Future<Map<String, String>> requestRegistrationTokenMsisdn(
    String hs,
    String country,
    String phoneNumber,
    int sendAttempt,
  ) async {
    _own();
    return _real.requestRegistrationTokenMsisdn(
      hs,
      country,
      phoneNumber,
      sendAttempt,
    );
  }

  @override
  Future<void> submitVerificationToken(
    String submitUrl,
    String sid,
    String clientSecret,
    String token,
  ) async {
    _own();
    return _real.submitVerificationToken(submitUrl, sid, clientSecret, token);
  }

  @override
  Future<void> startSync({bool fromLogin = false}) async {
    _own();
    return _real.startSync(fromLogin: fromLogin);
  }

  @override
  bool get isSyncRunning => _real.isSyncRunning;

  @override
  void stopSync() => _real.stopSync();

  @override
  void cancelRoomNotification(String roomId) =>
      _real.cancelRoomNotification(roomId);

  @override
  Future<BCRoom?> getRoom(String roomId) async {
    _own();
    return _real.getRoom(roomId);
  }

  @override
  Future<List<BCUser>> getMembers(String roomId) async {
    _own();
    return _real.getMembers(roomId);
  }

  @override
  Future<List<BCUser>> getMembersLocal(String roomId) async {
    _own();
    return _real.getMembersLocal(roomId);
  }

  @override
  Future<List<BCUser>> searchUserDirectory(
    String query, {
    int limit = 10,
  }) async {
    _own();
    return _real.searchUserDirectory(query, limit: limit);
  }

  @override
  Future<List<BCRoom>> getRooms() async {
    _own();
    return _real.getRooms();
  }

  @override
  Future<String?> sendMessage(
    String roomId,
    String contentJson, {
    String? sendToken,
  }) async {
    _own();
    return _real.sendMessage(roomId, contentJson, sendToken: sendToken);
  }

  @override
  Future<String?> sendMessageOnce(
    String roomId,
    String contentJson,
    String transactionId,
  ) async {
    _own();
    return _real.sendMessageOnce(roomId, contentJson, transactionId);
  }

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async {
    _own();
    return _real.getPendingSends(roomId);
  }

  @override
  Future<String?> sendTextMessage(String roomId, String text) async {
    _own();
    return _real.sendTextMessage(roomId, text);
  }

  @override
  Future<String?> sendCallEvent(
    String roomId,
    String eventType,
    String contentJson,
  ) async {
    _own();
    return _real.sendCallEvent(roomId, eventType, contentJson);
  }

  @override
  Future<String?> sendEvent(
    String roomId,
    String eventType,
    String contentJson, {
    String? sendToken,
  }) async {
    _own();
    return _real.sendEvent(
      roomId,
      eventType,
      contentJson,
      sendToken: sendToken,
    );
  }

  @override
  Future<String?> sendEdit(
    String roomId,
    String editEventId,
    String newText, {
    String msgtype = 'm.text',
    String? mentionsJson,
    String? originalContentJson,
  }) async {
    _own();
    return _real.sendEdit(
      roomId,
      editEventId,
      newText,
      msgtype: msgtype,
      mentionsJson: mentionsJson,
      originalContentJson: originalContentJson,
    );
  }

  @override
  Future<String?> sendReply(
    String roomId,
    String replyToEventId,
    String text, {
    String? mentionsJson,
  }) async {
    _own();
    return _real.sendReply(
      roomId,
      replyToEventId,
      text,
      mentionsJson: mentionsJson,
    );
  }

  @override
  Future<void> sendReaction(
    String roomId,
    String eventId,
    String reaction,
  ) async {
    _own();
    return _real.sendReaction(roomId, eventId, reaction);
  }

  @override
  Future<void> setTyping(String roomId, bool typing) async {
    _own();
    return _real.setTyping(roomId, typing);
  }

  @override
  Future<void> markRead(String roomId, String eventId) async {
    _own();
    return _real.markRead(roomId, eventId);
  }

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    _own();
    return _real.getMessages(roomId, from: from, limit: limit);
  }

  @override
  Future<void> redact(String roomId, String eventId, {String? reason}) async {
    _own();
    return _real.redact(roomId, eventId, reason: reason);
  }

  @override
  Future<String?> createRoom({
    String? name,
    String? topic,
    bool isDm = false,
    List<String>? inviteUserIds,
    bool? encrypt,
  }) async {
    _own();
    return _real.createRoom(
      name: name,
      topic: topic,
      isDm: isDm,
      inviteUserIds: inviteUserIds,
      encrypt: encrypt,
    );
  }

  @override
  Future<String?> uploadMedia(
    List<int> data,
    String mimeType, {
    String? filename,
  }) async {
    _own();
    return _real.uploadMedia(data, mimeType, filename: filename);
  }

  @override
  Future<Map<String, dynamic>?> uploadMediaForRoom(
    String roomId,
    List<int> data,
    String mimeType, {
    String? filename,
  }) async {
    _own();
    return _real.uploadMediaForRoom(roomId, data, mimeType, filename: filename);
  }

  @override
  Future<Map<String, dynamic>?> sendMedia(
    String roomId,
    List<int> data,
    String mimeType,
    String filename, {
    String? caption,
    String? replyEventId,
    int? width,
    int? height,
    int? durationMs,
    bool isVoice = false,
    bool videoNote = false,
    List<int>? thumbnailBytes,
    String? thumbnailMimeType,
    int? thumbnailWidth,
    int? thumbnailHeight,
    String? sendToken,
  }) async {
    _own();
    return _real.sendMedia(
      roomId,
      data,
      mimeType,
      filename,
      caption: caption,
      replyEventId: replyEventId,
      width: width,
      height: height,
      durationMs: durationMs,
      isVoice: isVoice,
      videoNote: videoNote,
      thumbnailBytes: thumbnailBytes,
      thumbnailMimeType: thumbnailMimeType,
      thumbnailWidth: thumbnailWidth,
      thumbnailHeight: thumbnailHeight,
      sendToken: sendToken,
    );
  }

  @override
  Future<int> keepUnsentMedia({
    Duration limit = const Duration(seconds: 10),
  }) async {
    _own();
    return _real.keepUnsentMedia(limit: limit);
  }

  @override
  Future<bool> cancelSend(String roomId, String localId) async {
    _own();
    return _real.cancelSend(roomId, localId);
  }

  @override
  Future<Map<String, dynamic>?> prepareStickerMedia(
    String roomId,
    String mxcUrl,
  ) async {
    _own();
    return _real.prepareStickerMedia(roomId, mxcUrl);
  }

  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async {
    _own();
    return _real.decryptMedia(jobId, fileJson);
  }

  @override
  Future<int> mediaCacheSize() async {
    _own();
    return _real.mediaCacheSize();
  }

  @override
  int? get serverUploadLimitBytes => _real.serverUploadLimitBytes;

  @override
  Future<int?> serverUploadLimit() async {
    _own();
    return _real.serverUploadLimit();
  }

  @override
  Future<void> archiveSentMedia(List<int> bytes) async {
    _own();
    return _real.archiveSentMedia(bytes);
  }

  @override
  Future<int> mediaArchiveSize() async {
    _own();
    return _real.mediaArchiveSize();
  }

  @override
  Future<int> deleteMediaArchive() async {
    _own();
    return _real.deleteMediaArchive();
  }

  @override
  Future<int> clearMediaCache() async {
    _own();
    return _real.clearMediaCache();
  }

  @override
  Future<int> pruneMediaCache({int maxAgeSecs = 0, int maxTotalMb = 0}) async {
    _own();
    return _real.pruneMediaCache(
      maxAgeSecs: maxAgeSecs,
      maxTotalMb: maxTotalMb,
    );
  }

  @override
  Future<String?> createSpace({
    String? name,
    String? topic,
    List<String>? inviteUserIds,
  }) async {
    _own();
    return _real.createSpace(
      name: name,
      topic: topic,
      inviteUserIds: inviteUserIds,
    );
  }

  @override
  Future<List<BCSpaceChild>> getSpaceChildren(String spaceId) async {
    _own();
    return _real.getSpaceChildren(spaceId);
  }

  @override
  Future<BCHierarchyPage> getSpaceHierarchy(
    String spaceId, {
    String? from,
  }) async {
    _own();
    return _real.getSpaceHierarchy(spaceId, from: from);
  }

  @override
  Future<BCThreadPage> getThreadRelations(
    String roomId,
    String threadRootId, {
    String? from,
  }) async {
    _own();
    return _real.getThreadRelations(roomId, threadRootId, from: from);
  }

  @override
  Future<void> markThreadRead(
    String roomId,
    String threadRootId,
    String eventId,
  ) async {
    _own();
    return _real.markThreadRead(roomId, threadRootId, eventId);
  }

  @override
  Future<List<BCThreadReceipt>> getThreadReceipts(
    String roomId,
    String threadId,
    String eventId,
  ) async {
    _own();
    return _real.getThreadReceipts(roomId, threadId, eventId);
  }

  @override
  Future<void> addSpaceChild(
    String spaceId,
    String childRoomId, {
    bool suggested = false,
    String? order,
  }) async {
    _own();
    return _real.addSpaceChild(
      spaceId,
      childRoomId,
      suggested: suggested,
      order: order,
    );
  }

  @override
  Future<void> removeSpaceChild(String spaceId, String childRoomId) async {
    _own();
    return _real.removeSpaceChild(spaceId, childRoomId);
  }

  @override
  Future<void> leaveRoom(String roomId) async {
    _own();
    return _real.leaveRoom(roomId);
  }

  @override
  Future<void> joinRoom(String roomId, {List<String> via = const []}) async {
    _own();
    return _real.joinRoom(roomId, via: via);
  }

  @override
  Future<Map<String, dynamic>> publicRooms({
    String? server,
    String? since,
    String? searchTerm,
    int limit = 50,
  }) async {
    _own();
    return _real.publicRooms(
      server: server,
      since: since,
      searchTerm: searchTerm,
      limit: limit,
    );
  }

  @override
  Future<void> knockRoom(String roomIdOrAlias, {String? reason}) async {
    _own();
    return _real.knockRoom(roomIdOrAlias, reason: reason);
  }

  @override
  Future<void> inviteUser(String roomId, String userId) async {
    _own();
    return _real.inviteUser(roomId, userId);
  }

  @override
  Future<void> kickUser(String roomId, String userId, {String? reason}) async {
    _own();
    return _real.kickUser(roomId, userId, reason: reason);
  }

  @override
  Future<void> banUser(String roomId, String userId, {String? reason}) async {
    _own();
    return _real.banUser(roomId, userId, reason: reason);
  }

  @override
  Future<void> unbanUser(String roomId, String userId) async {
    _own();
    return _real.unbanUser(roomId, userId);
  }

  @override
  Future<void> setPowerLevel(String roomId, String userId, int level) async {
    _own();
    return _real.setPowerLevel(roomId, userId, level);
  }

  @override
  Future<void> forgetRoom(String roomId) async {
    _own();
    return _real.forgetRoom(roomId);
  }

  @override
  Future<void> eraseMedia(List<String> mxcUrls) async {
    _own();
    return _real.eraseMedia(mxcUrls);
  }

  @override
  Future<void> eraseRoomMedia(String roomId) async {
    _own();
    return _real.eraseRoomMedia(roomId);
  }

  @override
  Future<void> enableEncryption(String roomId) async {
    _own();
    return _real.enableEncryption(roomId);
  }

  @override
  Future<String> abortPendingSend(String roomId, String txnId) async {
    _own();
    return _real.abortPendingSend(roomId, txnId);
  }

  @override
  Future<String> retryPendingSend(String roomId, String txnId) async {
    _own();
    return _real.retryPendingSend(roomId, txnId);
  }

  @override
  Future<void> discardRoomKey(String roomId) async {
    _own();
    return _real.discardRoomKey(roomId);
  }

  @override
  Future<void> clearMessageCache(String roomId) async {
    _own();
    return _real.clearMessageCache(roomId);
  }

  @override
  Future<void> setUnreadFlag(String roomId, bool unread) async {
    _own();
    return _real.setUnreadFlag(roomId, unread);
  }

  @override
  Future<String?> getRoomNotificationMode(String roomId) async {
    _own();
    return _real.getRoomNotificationMode(roomId);
  }

  @override
  Future<void> setRoomNotificationMode(String roomId, String mode) async {
    _own();
    return _real.setRoomNotificationMode(roomId, mode);
  }

  @override
  Future<void> unmuteRoom(
    String roomId,
    bool isEncrypted,
    bool isOneToOne,
  ) async {
    _own();
    return _real.unmuteRoom(roomId, isEncrypted, isOneToOne);
  }

  @override
  Future<void> setRoomFavourite(String roomId, bool isFavourite) async {
    _own();
    return _real.setRoomFavourite(roomId, isFavourite);
  }

  @override
  Future<void> setRoomLowPriority(String roomId, bool isLowPriority) async {
    _own();
    return _real.setRoomLowPriority(roomId, isLowPriority);
  }

  @override
  Future<void> setRoomArchived(String roomId, bool isArchived) async {
    _own();
    return _real.setRoomArchived(roomId, isArchived);
  }

  @override
  Future<List<BCSearchResult>> searchMessages(
    String query, {
    Set<String>? rooms,
  }) async {
    _own();
    return _real.searchMessages(query, rooms: rooms);
  }

  @override
  Future<void> setIsDirect(String roomId, bool direct) async {
    _own();
    return _real.setIsDirect(roomId, direct);
  }

  @override
  Future<void> sendPollResponse(
    String roomId,
    String pollEventId,
    List<String> answerIds,
  ) async {
    _own();
    return _real.sendPollResponse(roomId, pollEventId, answerIds);
  }

  @override
  Future<String?> getAccessToken() async {
    _own();
    return _real.getAccessToken();
  }

  @override
  Future<void> setProfileField(String key, String value) async {
    _own();
    return _real.setProfileField(key, value);
  }

  @override
  Future<String?> getProfileField(String key) async {
    _own();
    return _real.getProfileField(key);
  }

  @override
  Future<void> deleteProfileField(String key) async {
    _own();
    return _real.deleteProfileField(key);
  }

  @override
  Future<List<Map<String, String>>> listCustomProfileFields() async {
    _own();
    return _real.listCustomProfileFields();
  }

  @override
  Future<void> ignoreUser(String userId) async {
    _own();
    return _real.ignoreUser(userId);
  }

  @override
  Future<void> reportContent(
    String roomId,
    String eventId, {
    String? reason,
  }) async {
    _own();
    return _real.reportContent(roomId, eventId, reason: reason);
  }

  @override
  Future<void> deleteDevice(String deviceId) async {
    _own();
    return _real.deleteDevice(deviceId);
  }

  @override
  Future<void> deleteDeviceWithPassword(
    String deviceId,
    String password,
  ) async {
    _own();
    return _real.deleteDeviceWithPassword(deviceId, password);
  }

  @override
  Future<void> renameDevice(String deviceId, String displayName) async {
    _own();
    return _real.renameDevice(deviceId, displayName);
  }

  @override
  Future<Map<String, dynamic>> checkRecoveryKey(String key) async {
    _own();
    return _real.checkRecoveryKey(key);
  }

  @override
  Future<Map<String, dynamic>> newRecoveryKey() async {
    _own();
    return _real.newRecoveryKey();
  }

  @override
  Future<String?> getEvent(String roomId, String eventId) async {
    _own();
    return _real.getEvent(roomId, eventId);
  }

  @override
  Future<String?> getStateEvent(String roomId, String eventType) async {
    _own();
    return _real.getStateEvent(roomId, eventType);
  }

  @override
  Future<String?> getRoomImagePack(String roomId) async {
    _own();
    return _real.getRoomImagePack(roomId);
  }

  @override
  Future<String?> getUserImagePack() async {
    _own();
    return _real.getUserImagePack();
  }

  @override
  Future<String?> sendStateEvent(
    String roomId,
    String eventType,
    String stateKey,
    String contentJson,
  ) async {
    _own();
    return _real.sendStateEvent(roomId, eventType, stateKey, contentJson);
  }

  @override
  Future<String?> startLocationBeacon(
    String roomId,
    String description,
    int timeoutMs,
  ) async {
    _own();
    return _real.startLocationBeacon(roomId, description, timeoutMs);
  }

  @override
  Future<String?> sendBeaconUpdate(
    String roomId,
    String beaconInfoEventId,
    String geoUri,
  ) async {
    _own();
    return _real.sendBeaconUpdate(roomId, beaconInfoEventId, geoUri);
  }

  @override
  Future<String?> stopLocationBeacon(String roomId) async {
    _own();
    return _real.stopLocationBeacon(roomId);
  }

  @override
  Future<List<Map<String, dynamic>>> getReceipts(
    String roomId,
    String eventId,
  ) async {
    _own();
    return _real.getReceipts(roomId, eventId);
  }

  @override
  Future<Map<String, dynamic>> getReadUpTo(String roomId) async {
    _own();
    return _real.getReadUpTo(roomId);
  }

  @override
  Future<Map<String, dynamic>?> getPresence(String userId) async {
    _own();
    return _real.getPresence(userId);
  }

  @override
  Future<void> unignoreUser(String userId) async {
    _own();
    return _real.unignoreUser(userId);
  }

  @override
  Future<List<String>> getIgnoredUsers() async {
    _own();
    return _real.getIgnoredUsers();
  }

  @override
  Future<Map<String, dynamic>> resolveMentions(
    String text,
    List<BCUser> members,
  ) async {
    _own();
    return _real.resolveMentions(text, members);
  }

  @override
  Future<void> setAvatar(String roomId, String mxcUrl) async {
    _own();
    return _real.setAvatar(roomId, mxcUrl);
  }

  @override
  Future<void> setRoomName(String roomId, String name) async {
    _own();
    return _real.setRoomName(roomId, name);
  }

  @override
  Future<void> setRoomTopic(String roomId, String topic) async {
    _own();
    return _real.setRoomTopic(roomId, topic);
  }

  @override
  Future<void> pinEvent(String roomId, String eventId) async {
    _own();
    return _real.pinEvent(roomId, eventId);
  }

  @override
  Future<void> unpinEvent(String roomId, String eventId) async {
    _own();
    return _real.unpinEvent(roomId, eventId);
  }

  @override
  Future<String> getOwnDisplayName() async {
    _own();
    return _real.getOwnDisplayName();
  }

  @override
  Future<String> getOwnAvatarUrl() async {
    _own();
    return _real.getOwnAvatarUrl();
  }

  @override
  Future<void> setDisplayName(String name) async {
    _own();
    return _real.setDisplayName(name);
  }

  @override
  Stream<String> get onOwnAvatarChanged => _real.onOwnAvatarChanged;

  @override
  Future<void> setOwnAvatar(String mxcUrl) async {
    _own();
    return _real.setOwnAvatar(mxcUrl);
  }

  @override
  Future<Map<String, dynamic>> backupState() async {
    _own();
    return _real.backupState();
  }

  @override
  Future<void> enableBackup() async {
    _own();
    return _real.enableBackup();
  }

  @override
  Future<void> recoverBackup(String recoveryKey) async {
    _own();
    return _real.recoverBackup(recoveryKey);
  }

  @override
  Future<List<BCDevice>> getDevices(String userId) async {
    _own();
    return _real.getDevices(userId);
  }

  @override
  Future<void> verifyDevice(String userId, String deviceId) async {
    _own();
    return _real.verifyDevice(userId, deviceId);
  }

  @override
  Future<Map<String, dynamic>> crossSigningStatus() async {
    _own();
    return _real.crossSigningStatus();
  }

  @override
  Future<void> bootstrapCrossSigning() async {
    _own();
    return _real.bootstrapCrossSigning();
  }

  @override
  Future<void> bootstrapCrossSigningWithPassword(String password) async {
    _own();
    return _real.bootstrapCrossSigningWithPassword(password);
  }

  @override
  Future<String> getSsoUrl(String homeserver, String redirectUrl) async {
    _own();
    return _real.getSsoUrl(homeserver, redirectUrl);
  }

  @override
  Future<String> uiaFallbackUrl(
    String homeserver,
    String stage,
    String session,
  ) async {
    _own();
    return _real.uiaFallbackUrl(homeserver, stage, session);
  }

  @override
  Future<List<Map<String, dynamic>>> verificationIncoming() async {
    _own();
    return _real.verificationIncoming();
  }

  @override
  Future<void> verificationStart(String userId, String deviceId) async {
    _own();
    return _real.verificationStart(userId, deviceId);
  }

  @override
  Future<void> verificationAccept(String userId, String flowId) async {
    _own();
    return _real.verificationAccept(userId, flowId);
  }

  @override
  Future<Map<String, dynamic>> verificationStatus() async {
    _own();
    return _real.verificationStatus();
  }

  @override
  Future<void> verificationConfirm() async {
    _own();
    return _real.verificationConfirm();
  }

  @override
  Future<void> verificationMismatch() async {
    _own();
    return _real.verificationMismatch();
  }

  @override
  Future<void> verificationCancel() async {
    _own();
    return _real.verificationCancel();
  }

  @override
  Future<String?> ensureStoryRoom() async {
    _own();
    return _real.ensureStoryRoom();
  }

  @override
  Future<String?> postStory(
    String roomId,
    List<int> data,
    String mimeType,
    String storyMediaMsgtype, {
    String? filename,
    String overlayText = '',
    double overlayDx = -1.0,
    double overlayDy = -1.0,
  }) async {
    _own();
    return _real.postStory(
      roomId,
      data,
      mimeType,
      storyMediaMsgtype,
      filename: filename,
      overlayText: overlayText,
      overlayDx: overlayDx,
      overlayDy: overlayDy,
    );
  }

  @override
  Future<void> inviteStoryViewer(String userId) async {
    _own();
    return _real.inviteStoryViewer(userId);
  }

  @override
  Future<void> removeStoryViewer(String userId) async {
    _own();
    return _real.removeStoryViewer(userId);
  }

  @override
  Future<List<Map<String, dynamic>>> listStoryViewers() async {
    _own();
    return _real.listStoryViewers();
  }

  @override
  Future<List<Map<String, dynamic>>> storyFeed() async {
    _own();
    return _real.storyFeed();
  }

  @override
  Future<List<Map<String, dynamic>>> getStoryItems(String roomId) async {
    _own();
    return _real.getStoryItems(roomId);
  }

  @override
  Future<void> markStorySeen(String roomId, String eventId) async {
    _own();
    return _real.markStorySeen(roomId, eventId);
  }

  @override
  Future<void> deleteStory(String roomId, String eventId) async {
    _own();
    return _real.deleteStory(roomId, eventId);
  }

  @override
  String resolveMxc(String mxcUrl) => _real.resolveMxc(mxcUrl);

  @override
  MediaAccess get mediaAccess => _real.mediaAccess;

  @override
  Future<Map<String, dynamic>> downloadMedia(
    Map<String, dynamic> request,
  ) async {
    _own();
    return _real.downloadMedia(request);
  }

  @override
  void dispose() => _real.dispose();
}
