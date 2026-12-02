// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MEDIA-039 (attach-a-file "Photos & Videos" flow silently drops a
// picked file on a device with no dedicated Android Photo Picker, real
// on-device repro in requirements/audit/media_files.xml): root-caused to
// BareChat never calling image_picker's `retrieveLostData()`. Android's
// image_picker_android plugin persists a picked file's path to its own
// on-disk cache whenever the Dart-side call that launched the pick is no
// longer around to receive the result — exactly what happens if Android
// kills BareChat's whole process while the user is still browsing the
// native picker Activity (confirmed real on that requirement's own device).
// Without retrieveLostData(), that cached result is simply never read
// back. This confirms the fix (BCChatViewController._recoverLostMediaPick,
// called once from initState): a lost pick is recovered and staged the
// moment the chat screen (re)builds, with no user action needed.
import 'dart:io';
import 'dart:typed_data';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;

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

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  /// Same pre-existing, unrelated-to-this-fix overflow
  /// chat_view_camera_test.dart's own drainKnownUnrelatedError documents —
  /// surfaces the moment anything pumps BCChatView at all.
  void drainKnownUnrelatedError(WidgetTester tester) {
    final e = tester.takeException();
    if (e == null) return;
    expect(
      e.toString(),
      contains('RenderFlex overflowed'),
      reason: 'Unexpected exception during BCChatView pump: $e',
    );
  }

  /// _recoverLostMediaPick is fire-and-forget from initState: its
  /// getLostData()/readAsBytes() need a real event-loop turn flutter_test's
  /// fake-async zone never provides on its own — same bounded
  /// runAsync-then-pump polling loop as chat_view_camera_test.dart's own
  /// tapCameraTile, just waiting for the recovery to finish rather than for
  /// a tap's effect.
  Future<void> pumpUntilStaged(WidgetTester tester) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(deadline)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      if (find.byType(BCPendingAttachmentBar).evaluate().isNotEmpty) break;
    }
  }

  // covers: REQ-MEDIA-039
  group('BCChatView recovers a lost image_picker result (REQ-MEDIA-039)', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('bc_lost_pick_test');
      RecordPlatform.instance = _NoopRecordPlatform();
    });

    tearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    testWidgets(
      'a pick reported lost by getLostData() is staged automatically, with no tap',
      (tester) async {
        final file = File('${tmpDir.path}/recovered.png')
          ..writeAsBytesSync(_tinyPng);
        ImagePickerPlatform.instance = _FakeLostDataImagePickerPlatform(
          response: LostDataResponse(
            files: [XFile(file.path, mimeType: 'image/png')],
            type: RetrieveType.media,
          ),
        );

        tester.view.physicalSize = const Size(1200, 3200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCChatView(roomId: '!doesnotexist:localhost'),
          ),
        );
        await tester.pump(); // let L10n's deferred load resolve
        await tester.pump(const Duration(milliseconds: 500));
        drainKnownUnrelatedError(tester);

        await pumpUntilStaged(tester);

        final barFinder = find.byType(BCPendingAttachmentBar);
        expect(barFinder, findsOneWidget);
        final bar = tester.widget<BCPendingAttachmentBar>(barFinder);
        expect(bar.filename, 'recovered.png');
        expect(bar.bytes, _tinyPng);
      },
    );

    testWidgets(
      'an empty getLostData() response (the common case: no pick was lost) stages nothing',
      (tester) async {
        ImagePickerPlatform.instance = _FakeLostDataImagePickerPlatform(
          response: LostDataResponse.empty(),
        );

        tester.view.physicalSize = const Size(1200, 3200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCChatView(roomId: '!doesnotexist:localhost'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        drainKnownUnrelatedError(tester);

        expect(find.byType(BCPendingAttachmentBar), findsNothing);
      },
    );

    testWidgets(
      'a normal (not lost) pickMultipleMedia() pick still stages correctly '
      '(_stagePickedMedia refactor did not change ordinary behavior)',
      (tester) async {
        final file = File('${tmpDir.path}/recovered.png')
          ..writeAsBytesSync(_tinyPng);
        ImagePickerPlatform.instance = _FakeLostDataImagePickerPlatform(
          response: LostDataResponse.empty(),
          mediaFiles: [XFile(file.path, mimeType: 'image/png')],
        );

        tester.view.physicalSize = const Size(1200, 3200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCChatView(roomId: '!doesnotexist:localhost'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        drainKnownUnrelatedError(tester);
        // The lost-data recovery above must not have staged anything from
        // mediaFiles (only from a real getLostData() response) — confirms
        // the two paths are actually distinct before the real pick below.
        expect(find.byType(BCPendingAttachmentBar), findsNothing);

        final attach = find.byKey(ChatKeys.chatComposerAttachFile);
        expect(attach, findsOneWidget);
        await tester.tap(attach);
        await tester.pump(const Duration(milliseconds: 300));
        final photosTile = tester.widget<ListTile>(
          find.ancestor(
            of: find.text('Photos & Videos'),
            matching: find.byType(ListTile),
          ),
        );
        photosTile.onTap!();
        await pumpUntilStaged(tester);

        final barFinder = find.byType(BCPendingAttachmentBar);
        expect(barFinder, findsOneWidget);
        final bar = tester.widget<BCPendingAttachmentBar>(barFinder);
        expect(bar.filename, 'recovered.png');
        expect(bar.bytes, _tinyPng);
      },
    );
  });
}
