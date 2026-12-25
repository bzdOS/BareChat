// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_OWN_FILE_SEND_IN_VIEW_TEST
// purpose: an own attachment sent (attach -> file -> Send) while the list is at
//   the bottom leaves its pending bubble, with the Cancel upload control, inside
//   the visible message list; the upload never completes here (offline).
// END_OWN_FILE_SEND_IN_VIEW_TEST
import 'dart:async';
import 'dart:typed_data';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart'
    show MessageQueuedException;
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/linux_file_picker.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'b3_chat_view_harness.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';
import 'support/finders.g.dart';

class _Backend extends B3ChatBackend {
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    return BCMessagesResult([
      for (var i = 0; i < 30; i++)
        BCEvent(
          '\$m$i',
          senderId: i.isEven ? '@bob:localhost' : '@me:localhost',
          senderName: i.isEven ? 'Bob' : 'Me',
          body: 'history message number $i',
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: now - (30 - i) * 1000,
        ),
    ], end: '');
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
  }) => Completer<Map<String, dynamic>?>().future; // never completes

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async => [];

  // Offline: the core queues the text and reports it as queued.
  @override
  Future<String?> sendMessage(
    String roomId,
    String body, {
    String? sendToken,
  }) async => throw const MessageQueuedException('txn-text');
}

class _Picker extends FilePicker {
  _Picker(this.result);
  final FilePickerResult? result;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });
  tearDown(() => LinuxFilePickerWithParent.debugPickerOverride = null);

  Future<void> stageFile(WidgetTester tester) async {
    await tester.tap(find.byKey(ChatKeys.chatComposerAttachFile));
    await tester.pump(const Duration(milliseconds: 300));
    tester
        .widget<ListTile>(
          find.ancestor(
            of: find.text('Files'),
            matching: find.byType(ListTile),
          ),
        )
        .onTap!();
    await tester.pump(const Duration(milliseconds: 300));
    tester
        .widget<TextButton>(
          find
              .ancestor(
                of: find.text('Browse files…'),
                matching: find.byType(TextButton),
              )
              .first,
        )
        .onPressed!();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> sendStaged(WidgetTester tester) async {
    await tester.tap(ChatFinders.chatSendButtonByKey);
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(seconds: 1));
  }

  for (final startPixels in [0.0, 30.0, 59.0, 100.0, 400.0]) {
    for (final textFirst in [false, true]) {
      testWidgets(
        'pending own file bubble is inside the visible list after send '
        '(list ${startPixels}px above bottom, offline text first: $textFirst)',
        (tester) async {
          final picker = _Picker(
            FilePickerResult([
              PlatformFile(
                name: 'doc.bin',
                size: 4,
                bytes: Uint8List.fromList([1, 2, 3, 4]),
              ),
            ]),
          );
          FilePicker.platform = picker;
          LinuxFilePickerWithParent.debugPickerOverride = picker;
          final backend = _Backend();
          await pumpB3ChatView(tester, backend);
          tester.view.physicalSize = const Size(1280, 700);
          await tester.pump(const Duration(milliseconds: 200));

          final list = find.byType(ListView).first;
          final sc = tester.state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)).first,
          );
          expect(
            sc.position.maxScrollExtent,
            greaterThan(200),
            reason: 'precondition: history longer than the viewport',
          );
          if (textFirst) {
            await tester.enterText(find.byType(TextField).last, 'offline text');
            await tester.pump(const Duration(milliseconds: 100));
            await tester.tap(ChatFinders.chatSendButtonByKey);
            for (var i = 0; i < 20; i++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 20)),
              );
              await tester.pump(const Duration(milliseconds: 50));
            }
            await tester.pump(const Duration(seconds: 1));
          }
          await stageFile(tester);
          sc.position.jumpTo(startPixels);
          await tester.pump(const Duration(milliseconds: 100));
          expect(sc.position.pixels, startPixels);

          await sendStaged(tester);

          final cancel = find.byKey(ChatKeys.cancelUpload);
          expect(cancel, findsOneWidget);
          final viewport = tester.getRect(list);
          final c = tester.getRect(cancel);
          expect(
            viewport.contains(c.center),
            isTrue,
            reason:
                'cancel control $c must be inside the list viewport '
                '$viewport (scroll pixels ${sc.position.pixels})',
          );
        },
      );
    }
  }
}
