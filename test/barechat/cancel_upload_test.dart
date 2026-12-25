// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_CANCEL_UPLOAD_TEST
// purpose: REQ-MEDIA-074. An own attachment that is still uploading or queued
//   can be cancelled from its bubble: the core is asked to cancel it, the
//   bubble disappears, nothing is sent or redacted, other sends in the room
//   are untouched, and when the core says it was already sent the existing
//   delete (redact) path takes over.
// END_CANCEL_UPLOAD_TEST
import 'dart:async';
import 'dart:typed_data';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/linux_file_picker.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'b3_chat_view_harness.dart';
import 'support/finders.g.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

const _roomId = '!r:localhost';

/// Backend whose media sends stay pending until the test completes them, and
/// which records every cancel, redact and text send.
class _Backend extends B3ChatBackend {
  final gates = <Completer<Map<String, dynamic>?>>[];
  final tokens = <String?>[];
  final cancels = <({String room, String id})>[];
  final redacted = <String>[];
  final messages = <String>[];
  bool cancelAnswer = true;
  Completer<bool>? cancelGate;
  bool cancelThrows = false;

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
  }) {
    sentMedia.add((data: data, mime: mimeType, filename: filename));
    tokens.add(sendToken);
    final g = Completer<Map<String, dynamic>?>();
    gates.add(g);
    return g.future;
  }

  @override
  Future<bool> cancelSend(String roomId, String localId) async {
    cancels.add((room: roomId, id: localId));
    if (cancelGate != null) return cancelGate!.future;
    if (cancelThrows) throw StateError('core unreachable');
    return cancelAnswer;
  }

  @override
  Future<void> redact(String roomId, String eventId, {String? reason}) async {
    redacted.add(eventId);
  }

  @override
  Future<String?> sendMessage(String roomId, String contentJson, {String? sendToken}) async {
    messages.add(contentJson);
    return r'$text';
  }

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async => [];
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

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
  tearDown(BareChatBackend.resetBackend);

  ChatController make(_Backend b) {
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    addTearDown(c.dispose);
    c.events = [];
    return c;
  }

  group('controller', () {
    test('uploading attachment: cancel asks the core by the send token, drops '
        'the bubble, sends and redacts nothing', () async {
      final b = _Backend();
      final c = make(b);
      final sending = c.sendMedia([1, 2, 3], 'image/png', 'a.png', 'm.image');
      await _settle();
      final bubble = c.events.single;
      expect(b.tokens.single, bubble.id, reason: 'the token names the bubble');

      final cancelled = c.cancelUpload(bubble);
      await _settle();
      // The core answers the pending send with "cancelled".
      b.gates.single.completeError(const MessageCancelledException());
      expect(await cancelled, isTrue);
      expect(await sending, isNull);

      expect(b.cancels, [(room: _roomId, id: bubble.id)]);
      expect(c.events, isEmpty);
      expect(b.redacted, isEmpty);
      expect(b.messages, isEmpty);
    });

    test('queued attachment (txn known): cancel names the queue txn, the '
        'bubble goes, nothing is redacted', () async {
      final b = _Backend();
      final c = make(b);
      final sending = c.sendMedia([1], 'application/pdf', 'a.pdf', 'm.file');
      await _settle();
      b.gates.single.completeError(const MessageQueuedException('txn-77'));
      await sending;
      final queued = c.events.single;
      expect(queued.status, BCEventStatus.queued);

      expect(await c.cancelUpload(queued), isTrue);
      expect(b.cancels, [(room: _roomId, id: 'txn-77')]);
      expect(c.events, isEmpty);
      expect(b.redacted, isEmpty);
    });

    test('a second queued send in the room is untouched by the cancel',
        () async {
      final b = _Backend();
      final c = make(b);
      final first = c.sendMedia([1], 'image/png', 'one.png', 'm.image');
      await _settle();
      final second = c.sendMedia([2], 'image/png', 'two.png', 'm.image');
      await _settle();
      expect(c.events, hasLength(2));
      // New bubbles are inserted at the head of the list.
      final firstBubble = c.events.last;
      final secondBubble = c.events.first;

      final cancelled = c.cancelUpload(firstBubble);
      await _settle();
      b.gates[0].completeError(const MessageCancelledException());
      expect(await cancelled, isTrue);
      await first;
      // Only the first token was cancelled.
      expect(b.cancels.map((e) => e.id), [firstBubble.id]);
      expect(c.events.map((e) => e.id), [secondBubble.id]);

      b.gates[1].complete({'event_id': r'$two'});
      expect(await second, r'$two');
      expect(c.events.single.id, r'$two');
      expect(b.redacted, isEmpty);
    });

    test('core says already sent: falls back to the delete path and redacts '
        'the real event id', () async {
      final b = _Backend()..cancelAnswer = false;
      final c = make(b);
      final sending = c.sendMedia([1], 'image/png', 'a.png', 'm.image');
      await _settle();
      final bubble = c.events.single;

      final cancelled = c.cancelUpload(bubble);
      await _settle();
      expect(b.cancels, hasLength(1));
      expect(b.redacted, isEmpty, reason: 'the event id is not known yet');
      b.gates.single.complete({'event_id': r'$real'});
      expect(await sending, r'$real');
      expect(await cancelled, isTrue);
      expect(b.redacted, [r'$real']);
      expect(c.events.where((e) => e.id.startsWith('temp-')), isEmpty);
      expect(b.messages, isEmpty);
    });

    test('bubble leaves at once while cancelSend is still pending; true '
        'answer changes nothing', () async {
      final b = _Backend()..cancelGate = Completer<bool>();
      final c = make(b);
      final sending = c.sendMedia([1], 'image/png', 'a.png', 'm.image');
      await _settle();
      final bubble = c.events.single;

      final cancelled = c.cancelUpload(bubble);
      await _settle();
      expect(b.cancels, hasLength(1));
      expect(b.cancelGate!.isCompleted, isFalse);
      expect(c.events, isEmpty, reason: 'gone before the core answered');

      b.cancelGate!.complete(true);
      expect(await cancelled, isTrue);
      b.gates.single.completeError(const MessageCancelledException());
      await sending;
      expect(c.events, isEmpty);
      expect(b.redacted, isEmpty);
    });

    test('bubble leaves at once; false answer then redacts the real event',
        () async {
      final b = _Backend()..cancelGate = Completer<bool>();
      final c = make(b);
      final sending = c.sendMedia([1], 'image/png', 'a.png', 'm.image');
      await _settle();
      final bubble = c.events.single;

      final cancelled = c.cancelUpload(bubble);
      await _settle();
      expect(c.events, isEmpty);
      expect(b.redacted, isEmpty);

      b.cancelGate!.complete(false);
      await _settle();
      b.gates.single.complete({'event_id': r'$real'});
      expect(await sending, r'$real');
      expect(await cancelled, isTrue);
      expect(b.redacted, [r'$real']);
      expect(c.events.where((e) => e.id == bubble.id), isEmpty);
      expect(c.events.where((e) => !e.redacted), isEmpty);
    });

    test('cancelSend throws: bubble gone at once, fallback redacts', () async {
      final b = _Backend()..cancelThrows = true;
      final c = make(b);
      final sending = c.sendMedia([1], 'image/png', 'a.png', 'm.image');
      await _settle();
      final bubble = c.events.single;

      final cancelled = c.cancelUpload(bubble);
      await _settle();
      expect(b.cancels, hasLength(1));
      b.gates.single.complete({'event_id': r'$real'});
      expect(await sending, r'$real');
      expect(await cancelled, isTrue);
      expect(b.redacted, [r'$real']);
      expect(c.events.where((e) => !e.redacted), isEmpty);
    });
  });

  group('chat view', () {
    tearDown(() => LinuxFilePickerWithParent.debugPickerOverride = null);

    testWidgets('tapping the cancel control of an uploading attachment '
        'removes the bubble and cancels in the core', (tester) async {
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
      expect(ChatFinders.cancelUpload, findsNothing);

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
      await tester.tap(ChatFinders.chatSendButtonByKey);
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(backend.sentMedia, hasLength(1));
      expect(ChatFinders.cancelUploadByKey, findsOneWidget);

      await tester.tap(ChatFinders.cancelUploadByKey);
      // An ancestor may listen for a double tap: let that window pass.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(backend.cancels, hasLength(1));
      expect(backend.cancels.single.id, backend.tokens.single);
      expect(ChatFinders.cancelUploadByKey, findsNothing);
      expect(find.text('doc.bin'), findsNothing);
      expect(backend.redacted, isEmpty);
      expect(backend.messages, isEmpty);

      // The pending send ends the way the core ends a cancelled one.
      backend.gates.single.completeError(const MessageCancelledException());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('doc.bin'), findsNothing);
    });
  });
}
