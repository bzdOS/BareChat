// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Between the system picker closing and the files appearing above the composer
// the app may spend many seconds copying them: the composer says so, offers to
// cancel, and does not offer to record a voice message meanwhile.
import 'dart:async';
import 'dart:io';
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

import 'support/finders.g.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

class _SlowFilePicker extends FilePicker {
  // Created by the call itself, inside the test's fake-async zone: a completer
  // made in setUp would deliver outside it and no pump would ever see it.
  late Completer<FilePickerResult?> files;
  bool? askedForBytes;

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
  }) {
    askedForBytes = withData;
    return (files = Completer<FilePickerResult?>()).future;
  }

  void deliver() => files.complete(
    FilePickerResult([
      PlatformFile(
        name: 'video.mp4',
        size: 16,
        bytes: Uint8List.fromList(List.filled(16, 1)),
      ),
    ]),
  );
}

class _NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _SlowFilePicker picker;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });
  setUp(() {
    picker = _SlowFilePicker();
    FilePicker.platform = picker;
    LinuxFilePickerWithParent.debugPickerOverride = picker;
  });
  tearDown(() => LinuxFilePickerWithParent.debugPickerOverride = null);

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

  Future<void> startPick(WidgetTester tester) async {
    for (final step in [
      ChatFinders.chatComposerAttachFileByKey,
      ChatFinders.attachSheetFilesByKey,
      ChatFinders.recentFilesBrowseByKey,
    ]) {
      await tester.ensureVisible(step);
      await tester.tap(step);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  BCGlyph primaryIcon(WidgetTester tester) =>
      (tester.widget<IconButton>(ChatFinders.chatSendButtonByKey).icon as BCIcon)
          .glyph;

  testWidgets('a slow pick shows that files are being made ready, without '
      'the record button, and then stages them', (tester) async {
    await pumpChatView(tester);
    expect(primaryIcon(tester), BCIcons.mic);
    await startPick(tester);
    await tester.pump(const Duration(milliseconds: 400));

    expect(ChatFinders.preparingFiles, findsOneWidget);
    expect(primaryIcon(tester), isNot(BCIcons.mic));

    picker.deliver();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(ChatFinders.preparingFiles, findsNothing);
    expect(find.byType(BCPendingFilesBar), findsOneWidget);
  });

  testWidgets('cancel removes the row and a result that arrives afterwards '
      'is not attached', (tester) async {
    await pumpChatView(tester);
    await startPick(tester);
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(ChatFinders.cancelPreparingFilesByKey);
    await tester.pump();
    expect(ChatFinders.preparingFiles, findsNothing);
    expect(primaryIcon(tester), BCIcons.mic);

    picker.deliver();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(BCPendingFilesBar), findsNothing);
  });

  testWidgets(
    'on the desktop an open dialog prepares nothing: no row, the record button '
    'stays, and the picked file is read from its path afterwards',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('preparing');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/notes.txt')..writeAsStringSync('notes');

      await pumpChatView(tester);
      await startPick(tester);
      await tester.pump(const Duration(milliseconds: 400));

      expect(ChatFinders.preparingFiles, findsNothing);
      expect(primaryIcon(tester), BCIcons.mic);
      expect(picker.askedForBytes, isFalse);

      picker.files.complete(
        FilePickerResult([
          PlatformFile(name: 'notes.txt', size: 5, path: file.path),
        ]),
      );
      // A real file read: each of its steps needs the real event loop and then
      // a pump to run the continuation.
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }

      final bar = tester.widget<BCPendingFilesBar>(
        find.byType(BCPendingFilesBar),
      );
      expect(bar.files.single.size, 5);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}
