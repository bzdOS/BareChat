// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MEDIA-025 (issues #2174/#2724): capturing a photo with the device
// camera must stage it in the message composition field ready to send —
// not upload-and-send it immediately with no way to review or back out.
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

/// Returns a fixed local file path standing in for whatever temp file a
/// real camera capture would write to. cross_file's `XFile.name` on the io
/// backend is derived from `path` (the `name:` constructor parameter is
/// explicitly ignored there — see cross_file's own doc comment), so a real
/// file path is required for a faithful fake, not `XFile.fromData`.
class _FakeCameraImagePickerPlatform extends ImagePickerPlatform {
  _FakeCameraImagePickerPlatform(this.filePath);
  final String filePath;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    expect(source, ImageSource.camera);
    return XFile(filePath, mimeType: 'image/jpeg');
  }
}

/// BCChatView eagerly constructs a VoiceUseCase/AudioRecorder (unrelated to
/// camera capture) whose constructor calls RecordPlatform.instance.create()
/// — with no fake installed that hits a real, unregistered platform channel
/// and throws MissingPluginException. A no-op fake avoids that.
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

  Future<void> tapCameraTile(WidgetTester tester) async {
    final attach = find.byKey(ChatKeys.chatComposerAttachFile);
    expect(attach, findsOneWidget);
    await tester.tap(attach);
    await tester.pump(const Duration(milliseconds: 300));
    final camera = find.text('Camera');
    expect(camera, findsOneWidget);
    // The attach sheet's ListTiles can render below the fixed-size test
    // viewport depending on text scale/theme padding — invoking the
    // ListTile's own onTap directly (the exact callback a real tap would
    // fire) sidesteps that layout fragility instead of depending on
    // precise on-screen hit-testing coordinates.
    final tile = tester.widget<ListTile>(
      find.ancestor(of: camera, matching: find.byType(ListTile)),
    );
    // Real dart:io file I/O inside _pickCamera (readAsBytes()) needs a real
    // event-loop turn that a plain tester.pump() (running inside
    // flutter_test's fake-async zone) never provides — tester.runAsync()
    // steps outside that zone for the duration of a callback so real I/O
    // actually completes (same pattern image_editor_test.dart's own comment
    // documents hitting for a different staged-image flow). A rebuild still
    // only happens on an actual tester.pump() though (runAsync doesn't
    // pump frames), so this alternates short real-time waits (runAsync)
    // with a pump()+check, instead of one fixed-length wait — under this
    // environment's actual load (many parallel sibling test/build
    // processes sharing the machine) a single fixed ~300ms delay was
    // observed to be too short often enough to flake a full-suite run,
    // even though it was always plenty on an idle machine. This polls up
    // to ~5s total, which is fast on the common case and only spends extra
    // wall-clock time when the machine is genuinely under load.
    tile.onTap!();
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(deadline)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      if (find.byType(BCPendingAttachmentBar).evaluate().isNotEmpty) break;
    }
  }

  /// The room screen has a pre-existing issue, unrelated to camera capture,
  /// that surfaces the moment anything actually pumps BCChatView for the
  /// first time (it has no other test coverage at all): the AppBar's custom
  /// `leading` Row (back button + room avatar) is wider than AppBar's fixed
  /// 56dp leading slot, a real RenderFlex overflow independent of screen
  /// size. Draining it here (and asserting it's exactly that, not something
  /// this fix introduced) keeps the REQ-MEDIA-025-specific assertions below
  /// from failing on unrelated, pre-existing noise. (Separately,
  /// `_fetchUntil`'s history fetch also fails, with "GetMessages failed" —
  /// but that's caught and logged inside the app itself, so it never
  /// reaches here as a pending test exception.)
  void drainKnownUnrelatedError(WidgetTester tester) {
    final e = tester.takeException();
    if (e == null) return;
    expect(
      e.toString(),
      contains('RenderFlex overflowed'),
      reason: 'Unexpected exception during BCChatView pump: $e',
    );
  }

  // covers: REQ-MEDIA-025
  group('BCChatView camera capture (REQ-MEDIA-025)', () {
    late Directory tmpDir;
    late File cameraFile;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('bc_camera_test');
      cameraFile = File('${tmpDir.path}/camera_photo.jpg')
        ..writeAsBytesSync(_tinyPng);
      ImagePickerPlatform.instance = _FakeCameraImagePickerPlatform(
        cameraFile.path,
      );
      RecordPlatform.instance = _NoopRecordPlatform();
    });

    tearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    testWidgets(
      'stages the captured photo in the composer instead of sending it immediately',
      (tester) async {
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

        await tapCameraTile(tester);

        // The photo is staged, not sent: BCPendingAttachmentBar shows it
        // (this requirement's own <verify> wording: "the photo appears in
        // the message composition field ready to send") with its real
        // bytes and filename, and there is no "Uploading..." feedback,
        // because nothing has been uploaded yet.
        final barFinder = find.byType(BCPendingAttachmentBar);
        expect(barFinder, findsOneWidget);
        final bar = tester.widget<BCPendingAttachmentBar>(barFinder);
        expect(bar.filename, 'camera_photo.jpg');
        expect(bar.bytes, _tinyPng);
        expect(find.text('Uploading...'), findsNothing);

        // Cancel actually discards it — a real "back out with no send"
        // path that never existed before this fix (the old flow forced a
        // send either way, with no way to just discard the capture).
        expect(bar.onCancel, isNotNull);
        bar.onCancel();
        await tester.pump();
        expect(find.byType(BCPendingAttachmentBar), findsNothing);
      },
    );

    testWidgets('offers an Edit action on the staged camera photo', (
      tester,
    ) async {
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

      await tapCameraTile(tester);

      final bar = tester.widget<BCPendingAttachmentBar>(
        find.byType(BCPendingAttachmentBar),
      );
      expect(bar.onEdit, isNotNull);
    });
  });
}
