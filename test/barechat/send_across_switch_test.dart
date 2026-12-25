// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_SEND_ACROSS_SWITCH_TEST
// purpose: The account is left while an attachment is still being sent: no
//   error is shown, and nothing of the file reaches the account moved to.
// intent: The send's wait ends with "session closed" (the request stays in the
//   leaving account's queue). What the screen does after it must go through the
//   handle it was opened with, not through whichever account is live by then.
// END_SEND_ACROSS_SWITCH_TEST
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _id = '!leaving:localhost';

final _tinyPng = Uint8List.fromList([
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

/// Stands in for image_picker_android's own on-disk cache: `getLostData()`
/// returns whatever [response] is set to (a stand-in for "the plugin
/// persisted a result nobody ever asked for yet"), and `getMedia()` returns
/// [mediaFiles] (a stand-in for a normal, in-process pick) so the same fake
/// covers both the recovery path and an ordinary "Photos & Videos" pick.
class _FakeLostDataImagePickerPlatform extends ImagePickerPlatform {
  _FakeLostDataImagePickerPlatform({
    required this.response,
    this.mediaFiles = const [],
  });
  final LostDataResponse response;
  final List<XFile> mediaFiles;

  @override
  Future<LostDataResponse> getLostData() async => response;

  @override
  Future<List<XFile>> getMedia({required MediaOptions options}) async =>
      mediaFiles;
}

/// Same reasoning as chat_view_camera_test.dart's own copy of this class:
/// BCChatView eagerly constructs a VoiceUseCase/AudioRecorder unrelated to
/// this test, whose constructor calls RecordPlatform.instance.create() —
/// with no fake installed that hits a real, unregistered platform channel
/// and throws MissingPluginException.
class _NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Backend implements MatrixBackend {
  List<BCSyncResult?> pollResults = const [];
  List<Map<String, dynamic>> pending = const [];
  int polled = 0;
  Completer<void>? gate;
  int sends = 0;
  final archived = <int>[];
  @override
  Future<void> archiveSentMedia(List<int> bytes) async =>
      archived.add(bytes.length);
  @override
  void dispose() {}
  @override
  Future<void> setTyping(String roomId, bool typing) async {}

  @override
  String? get userId => '@me:localhost';
  @override
  Future<int> mediaUploadLimit() async => -1;
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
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
    sends++;
    await gate!.future;
    // what the core's wait answers once its session has been released
    throw const SessionClosedError();
  }

  @override
  Future<BCSyncResult?> syncPoll() async {
    if (polled >= pollResults.length) return null;
    return pollResults[polled++];
  }

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(<BCEvent>[], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async => null;
  @override
  Future<List<BCRoom>> getRooms() async => [];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  Future<List<String>> getIgnoredUsers() async => const [];
  @override
  Future<String?> getRoomImagePack(String roomId) async => null;
  @override
  Future<String?> getUserImagePack() async => null;
  @override
  Future<List<BCUser>> getMembers(String roomId) async => const [];
  @override
  String? getAccessTokenSync() => null;
  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      pending;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });

  testWidgets('account left during a send: no error, nothing to the next one', (
    tester,
  ) async {
    final leaving = _Backend()..gate = Completer<void>();
    final next = _Backend();
    BareChatBackend.injectTestBackend(leaving);
    addTearDown(BareChatBackend.resetBackend);
    RecordPlatform.instance = _NoopRecordPlatform();
    final dir = Directory.systemTemp.createTempSync('bc_across_switch');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/picked.png')..writeAsBytesSync(_tinyPng);
    ImagePickerPlatform.instance = _FakeLostDataImagePickerPlatform(
      response: LostDataResponse(
        files: [XFile(file.path, mimeType: 'image/png')],
        type: RetrieveType.media,
      ),
    );
    tester.view.physicalSize = const Size(1200, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    Future<void> real() async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      tester.takeException();
    }

    final messenger = GlobalKey<ScaffoldMessengerState>();
    Widget app(Widget home) => MaterialApp(
      scaffoldMessengerKey: messenger,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: home,
    );
    await tester.pumpWidget(app(const BCChatView(roomId: _id)));
    for (
      var i = 0;
      i < 100 && find.byType(BCPendingAttachmentBar).evaluate().isEmpty;
      i++
    ) {
      await real();
    }
    expect(find.byType(BCPendingAttachmentBar), findsOneWidget);
    await tester.tap(find.byKey(ChatKeys.chatSendButton));
    for (var i = 0; i < 100 && leaving.sends == 0; i++) {
      await real();
    }
    expect(leaving.sends, 1, reason: 'the attachment is on its way');

    // the account is left: its screens go first, then its core
    await tester.pumpWidget(app(const Scaffold()));
    BareChatBackend().dispose();
    BareChatBackend.injectTestBackend(next);
    leaving.gate!.complete();
    for (var i = 0; i < 10; i++) {
      await real();
    }

    expect(find.byType(SnackBar), findsNothing);
    expect(
      next.archived,
      isEmpty,
      reason: 'the file belongs to the account that was left',
    );
  });
}
