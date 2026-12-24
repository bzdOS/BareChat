// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Shared harness for the chat-view behaviour tests that replaced source-text
// checks: a scripted backend that lets the real BCChatView open a room, with
// hooks for the member reads and a capture of what is sent as media.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record_platform_interface/record_platform_interface.dart';

class B3NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// One message from Bob; members and media sends are scripted by the test.
class B3ChatBackend implements MatrixBackend, LocalMembersSource {
  B3ChatBackend({this.members, this.membersLocal});

  /// Called for each full member read, in call order. Default: empty list.
  Future<List<BCUser>> Function(int call)? members;

  /// Called for each local member read. Default: empty list.
  Future<List<BCUser>> Function(int call)? membersLocal;

  int fullCalls = 0;
  int localCalls = 0;
  final sentMedia = <({List<int> data, String mime, String filename})>[];

  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => null;
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([
    BCEvent(
      '\$m0',
      senderId: '@bob:localhost',
      senderName: 'Bob',
      body: 'hello',
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
    ),
  ], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', memberCount: 2, isEncrypted: false);
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom('!r:localhost', name: 'Room', memberCount: 2, isEncrypted: false),
  ];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  Future<List<String>> getIgnoredUsers() async => const [];
  @override
  Future<String?> getRoomImagePack(String roomId) async => null;
  @override
  Future<String?> getUserImagePack() async => null;
  @override
  Future<List<BCUser>> getMembers(String roomId) {
    final call = fullCalls++;
    return members?.call(call) ?? Future.value(const <BCUser>[]);
  }

  @override
  Future<List<BCUser>> getMembersLocal(String roomId) {
    final call = localCalls++;
    return membersLocal?.call(call) ?? Future.value(const <BCUser>[]);
  }

  @override
  String? getAccessTokenSync() => null;
  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async => null;
  @override
  Future<void> setTyping(String roomId, bool typing) async {}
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
    sentMedia.add((data: data, mime: mimeType, filename: filename));
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Installs [backend] and pumps the real BCChatView for `!r:localhost`, then
/// [frames] more frames for its loads to land.
Future<void> pumpB3ChatView(
  WidgetTester tester,
  B3ChatBackend backend, {
  int frames = 10,
}) async {
  RecordPlatform.instance = B3NoopRecordPlatform();
  BareChatBackend.injectTestBackend(backend);
  addTearDown(BareChatBackend.resetBackend);
  tester.view.physicalSize = const Size(1280, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: const BCChatView(roomId: '!r:localhost'),
    ),
  );
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}
