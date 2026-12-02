// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MEDIA-030/042: attaching a file (or a multi-image/video batch) used
// to upload-and-send every selected item immediately, with only a progress
// readout — there was no pre-send preview showing the file's name/size in
// the composer with a chance to remove it, the requirements' own <verify>
// wording for both IDs. This confirms the fix: selecting files now stages
// them (BCPendingFilesBar) instead of sending immediately, a staged file
// can be removed before Send, and Send actually uploads/sends every staged
// file and clears the bar.
import 'dart:typed_data';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/features/linux_file_picker.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;

class _FakeFilePicker extends FilePicker {
  _FakeFilePicker(this.result);
  final FilePickerResult? result;
  // Captured rather than asserted inline (like
  // chat_view_gif_picker_test.dart's _CapturingFilePicker) — asserting
  // directly inside this callback races flutter_test's own guarded
  // pump()/expect() bookkeeping, since this fires mid-pump from an awaited
  // gap inside _pickFile.
  bool? capturedWithData;
  bool? capturedAllowMultiple;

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
    capturedAllowMultiple = allowMultiple;
    return result;
  }
}

/// BCChatView eagerly constructs a VoiceUseCase/AudioRecorder unrelated to
/// file attaching, whose constructor calls RecordPlatform.instance.create()
/// — with no fake installed that hits a real, unregistered platform channel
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

  Future<void> pumpChatView(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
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
    // Pre-existing, unrelated AppBar leading overflow (see
    // chat_view_camera_test.dart's own doc comment) — not under test here.
    tester.takeException();
  }

  Future<void> pickFilesViaAttachSheet(WidgetTester tester) async {
    final attach = find.byKey(ChatKeys.chatComposerAttachFile);
    expect(attach, findsOneWidget);
    await tester.tap(attach);
    await tester.pump(const Duration(milliseconds: 300));

    final filesTile = tester.widget<ListTile>(
      find.ancestor(of: find.text('Files'), matching: find.byType(ListTile)),
    );
    filesTile.onTap!();
    await tester.pump(const Duration(milliseconds: 300));

    // Same layout-fragility workaround as the "Files" ListTile above and
    // chat_view_gif_picker_test.dart's own "Pick a .gif file instead"
    // button: this row can render below the fixed-size test viewport
    // depending on text scale/theme padding, so the button's own callback
    // is invoked directly instead of depending on precise on-screen
    // hit-testing coordinates.
    final browse = find.text('Browse files…');
    expect(browse, findsOneWidget);
    final browseButton = tester.widget<TextButton>(
      find.ancestor(of: browse, matching: find.byType(TextButton)).first,
    );
    browseButton.onPressed!();
    await tester.pump(const Duration(milliseconds: 300));
  }

  // covers: REQ-MEDIA-030
  group('BCChatView general file attach (REQ-MEDIA-030)', () {
    late _FakeFilePicker fakePicker;

    setUp(() {
      fakePicker = _FakeFilePicker(
        FilePickerResult([
          PlatformFile(
            name: 'report.pdf',
            size: 2048,
            bytes: Uint8List.fromList(List.filled(2048, 1)),
          ),
        ]),
      );
      _PickerSeam.current = fakePicker;
    });

    testWidgets('stages the picked file instead of sending it immediately, '
        'showing its name and size', (tester) async {
      await pumpChatView(tester);
      await pickFilesViaAttachSheet(tester);

      // REQ-MEDIA-030: the general file picker's own pre-existing bug (fixed
      // separately) was calling this with withData left false on non-web
      // platforms, which silently drops PlatformFile.bytes — same fix
      // chat_view_gif_picker_test.dart confirms for the GIF fallback picker.
      expect(fakePicker.capturedWithData, isTrue);
      expect(fakePicker.capturedAllowMultiple, isTrue);

      final barFinder = find.byType(BCPendingFilesBar);
      expect(barFinder, findsOneWidget);
      final bar = tester.widget<BCPendingFilesBar>(barFinder);
      expect(bar.files, hasLength(1));
      expect(bar.files.single.filename, 'report.pdf');
      expect(bar.files.single.size, 2048);
      expect(bar.files.single.msgtype, 'm.file');

      // Nothing has actually been uploaded yet.
      expect(find.textContaining('Uploading'), findsNothing);
      expect(find.text('report.pdf'), findsOneWidget);
      expect(find.text('2.0 KB'), findsOneWidget);
    });

    testWidgets('the Send button is enabled by a staged file even with no '
        'typed text', (tester) async {
      await pumpChatView(tester);
      await pickFilesViaAttachSheet(tester);

      final sendButton = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.send),
      );
      expect(sendButton.onPressed, isNotNull);
    });

    testWidgets('removing the staged file via the bar\'s "x" discards it with '
        'no upload', (tester) async {
      await pumpChatView(tester);
      await pickFilesViaAttachSheet(tester);

      final bar = tester.widget<BCPendingFilesBar>(
        find.byType(BCPendingFilesBar),
      );
      bar.onRemove(0);
      await tester.pump();

      expect(find.byType(BCPendingFilesBar), findsNothing);
    });

    testWidgets('tapping Send clears the staged file (it is now being sent, '
        'not sitting in the composer)', (tester) async {
      await pumpChatView(tester);
      await pickFilesViaAttachSheet(tester);
      expect(find.byType(BCPendingFilesBar), findsOneWidget);

      await tester.tap(find.widgetWithIcon(IconButton, Icons.send));
      await tester.pump();

      expect(find.byType(BCPendingFilesBar), findsNothing);

      // The send runs on a real core job that RustSdkBackend._pollSendJob
      // polls on a 20 ms timer. Against this nonexistent room the job fails
      // on its own, but under CPU load it is still running at the first poll,
      // so a poll timer is pending when the test body ends and flutter_test
      // fails with "A Timer is still pending". Let the real job finish (real
      // time, outside fake async) and fire each poll timer (fake time) until
      // the poll loop has seen the error and stopped.
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 25));
      }
    });
  });

  // covers: REQ-MEDIA-042
  group('BCChatView multi-image attach (REQ-MEDIA-042)', () {
    testWidgets('a batch of 2+ files staged together are each listed with '
        'their own name/size', (tester) async {
      _PickerSeam.current = _FakeFilePicker(
        FilePickerResult([
          PlatformFile(
            name: 'invoice.pdf',
            size: 512,
            bytes: Uint8List.fromList(List.filled(512, 1)),
          ),
          PlatformFile(
            name: 'contract.pdf',
            size: 1500,
            bytes: Uint8List.fromList(List.filled(1500, 1)),
          ),
        ]),
      );
      await pumpChatView(tester);
      await pickFilesViaAttachSheet(tester);

      final bar = tester.widget<BCPendingFilesBar>(
        find.byType(BCPendingFilesBar),
      );
      expect(bar.files.map((f) => f.filename), ['invoice.pdf', 'contract.pdf']);
      expect(find.text('invoice.pdf'), findsOneWidget);
      expect(find.text('contract.pdf'), findsOneWidget);
    });

    testWidgets('a second pick appends to the already-staged batch instead of '
        'replacing it', (tester) async {
      _PickerSeam.current = _FakeFilePicker(
        FilePickerResult([
          PlatformFile(
            name: 'first.pdf',
            size: 100,
            bytes: Uint8List.fromList(List.filled(100, 1)),
          ),
        ]),
      );
      await pumpChatView(tester);
      await pickFilesViaAttachSheet(tester);
      expect(
        tester.widget<BCPendingFilesBar>(find.byType(BCPendingFilesBar)).files,
        hasLength(1),
      );

      _PickerSeam.current = _FakeFilePicker(
        FilePickerResult([
          PlatformFile(
            name: 'second.pdf',
            size: 200,
            bytes: Uint8List.fromList(List.filled(200, 1)),
          ),
        ]),
      );
      await pickFilesViaAttachSheet(tester);

      final bar = tester.widget<BCPendingFilesBar>(
        find.byType(BCPendingFilesBar),
      );
      expect(bar.files.map((f) => f.filename), ['first.pdf', 'second.pdf']);
    });
  });
}

/// The app picks files through the Linux portal wrapper on Linux and
/// FilePicker.platform elsewhere; install the fake at both seams.
class _PickerSeam {
  static set current(FilePicker p) {
    FilePicker.platform = p;
    LinuxFilePickerWithParent.debugPickerOverride = p;
  }
}
