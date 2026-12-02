// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MEDIA-030: the GIF-search sheet's "Pick a .gif file instead" fallback
// (_pickGif in chat_view.dart) called FilePicker.platform.pickFiles(...)
// without `withData: true` — file_picker's non-web backends default that to
// false, so PlatformFile.bytes silently comes back null on Android/iOS/
// desktop (the exact bug already fixed for the general file attach picker,
// but missed here). This confirms the fix actually passes withData: true.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/features/linux_file_picker.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;

class _CapturingFilePicker extends FilePicker {
  bool? capturedWithData;
  FileType? capturedType;
  List<String>? capturedExtensions;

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
  }) async {
    capturedWithData = withData;
    capturedType = type;
    capturedExtensions = allowedExtensions;
    // Returning null here (as if the user backed out of the picker) is
    // deliberate: it's enough to prove *how* _pickGif calls pickFiles
    // (this test's actual target) while keeping the test clear of
    // ChatController.sendMedia's real network path, which is exercised
    // elsewhere and isn't what this fix is about.
    return null;
  }
}

/// BCChatView eagerly constructs a VoiceUseCase/AudioRecorder (unrelated to
/// GIF picking) whose constructor calls RecordPlatform.instance.create() —
/// with no fake installed that hits a real, unregistered platform channel
/// and throws MissingPluginException.
class _NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  tearDown(() => LinuxFilePickerWithParent.debugPickerOverride = null);
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  testWidgets(
    '_pickGif\'s "Pick a .gif file instead" fallback passes withData: true',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 3200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      final fakePicker = _CapturingFilePicker();
      _PickerSeam.current = fakePicker;
      RecordPlatform.instance = _NoopRecordPlatform();

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCChatView(roomId: '!doesnotexist:localhost'),
        ),
      );
      await tester.pump(); // let L10n's deferred load resolve
      await tester.pump(const Duration(milliseconds: 500));
      tester
          .takeException(); // pre-existing AppBar leading overflow, not under test

      final attach = find.byKey(ChatKeys.chatComposerAttachFile);
      await tester.tap(attach);
      await tester.pump(const Duration(milliseconds: 300));

      final gifTile = tester.widget<ListTile>(
        find.ancestor(of: find.text('GIF'), matching: find.byType(ListTile)),
      );
      gifTile.onTap!();
      await tester.pump(const Duration(milliseconds: 300));

      final browseButton = find.text('Pick a .gif file instead');
      expect(browseButton, findsWidgets);
      tester
          .widget<TextButton>(
            find
                .ancestor(
                  of: browseButton.first,
                  matching: find.byType(TextButton),
                )
                .first,
          )
          .onPressed!();
      await tester.pump(const Duration(milliseconds: 300));

      // The fake picker returns null (as if the user backed out) so
      // _pickGif returns right after this call, before ever reaching
      // ChatController.sendMedia's real network path — keeping this test
      // focused on the one thing REQ-MEDIA-030's gap was actually about:
      // how pickFiles(...) itself gets called.
      expect(fakePicker.capturedWithData, isTrue);
      expect(fakePicker.capturedType, FileType.custom);
      expect(fakePicker.capturedExtensions, ['gif']);
    },
  );
}

/// The app picks files through the Linux portal wrapper on Linux and
/// FilePicker.platform elsewhere; install the fake at both seams.
class _PickerSeam {
  static set current(FilePicker p) {
    FilePicker.platform = p;
    LinuxFilePickerWithParent.debugPickerOverride = p;
  }
}
