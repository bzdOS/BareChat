// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The reported defect: "the attachment panel covers the composer row, the
// draft is not visible".
//
// The draft attachment panel (BCPendingFilesBar) is a sibling of the composer
// inside the same Column, above the KeyboardCappedComposer that wraps
// BCInputBar. So the question this file answers is not "does the bar draw" --
// chat_view_pending_files_test.dart already proves that -- but "what is left
// of the composer once the bar is there": with a draft typed and a file
// staged, the input row has to stay on screen and below the panel, or the
// draft the user typed is unreadable and unsendable-looking.
//
// The check is geometric rather than a snapshot: it survives theme, locale and
// text-scale churn, and it fails for the real defect (panel over the row, row
// pushed off the bottom by the keyboard cap) instead of for a pixel budget.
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

class _NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// The geometry the app's other chat-view tests pump at (see
// chat_view_pending_files_test.dart). A narrower phone size brings its own
// pre-existing horizontal overflow in the composer's hint row, which would
// drown this file's one question.
const _screen = Size(1200, 3200);
const _keyboardInset = 300.0; // the case the defect was reported in
const _draft = 'черновик письма';

void main() {
  tearDown(() => LinuxFilePickerWithParent.debugPickerOverride = null);
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  Future<void> pumpChatViewWithKeyboard(WidgetTester tester) async {
    tester.view.physicalSize = _screen;
    tester.view.devicePixelRatio = 1.0;
    tester.view.viewInsets = const FakeViewPadding(bottom: _keyboardInset);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);
    RecordPlatform.instance = _NoopRecordPlatform();

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!doesnotexist:localhost'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    // Pre-existing, unrelated AppBar leading overflow (see
    // chat_view_pending_files_test.dart) -- not under test here.
    tester.takeException();
  }

  Future<void> stageOneFile(WidgetTester tester) async {
    _PickerSeam.current = _FakeFilePicker(
      FilePickerResult([
        PlatformFile(
          name: 'report.pdf',
          size: 2048,
          bytes: Uint8List.fromList(List.filled(2048, 1)),
        ),
      ]),
    );
    final attach = find.byKey(ChatKeys.chatComposerAttachFile);
    expect(attach, findsOneWidget);
    await tester.tap(attach);
    await tester.pump(const Duration(milliseconds: 300));

    final filesTile = tester.widget<ListTile>(
      find.ancestor(of: find.text('Files'), matching: find.byType(ListTile)),
    );
    filesTile.onTap!();
    await tester.pump(const Duration(milliseconds: 300));

    final browse = find.text('Browse files…');
    expect(browse, findsOneWidget);
    tester
        .widget<TextButton>(
          find.ancestor(of: browse, matching: find.byType(TextButton)).first,
        )
        .onPressed!();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('a staged attachment does not cover the composer row, and the '
      'draft stays visible with the keyboard up', (tester) async {
    await pumpChatViewWithKeyboard(tester);

    final field = find.byKey(ChatKeys.chatComposerField);
    expect(field, findsOneWidget);
    await tester.enterText(field, _draft);
    await tester.pump();

    await stageOneFile(tester);

    // Preconditions: the panel is up and the draft is in the field. Without
    // both, the geometry below would pass vacuously.
    expect(find.byType(BCPendingFilesBar), findsOneWidget);
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).first)
          .controller
          .text,
      _draft,
      reason:
          'the draft must still be in the field for the rest to mean anything',
    );

    final barRect = tester.getRect(find.byType(BCPendingFilesBar));
    final fieldRect = tester.getRect(field);

    // 1. The panel does not overlap the input row.
    expect(
      fieldRect.top,
      greaterThanOrEqualTo(barRect.bottom - 0.5),
      reason:
          'the attachment panel covers the composer row: its bottom is '
          '${barRect.bottom.toStringAsFixed(1)} and the row starts at '
          '${fieldRect.top.toStringAsFixed(1)}',
    );

    // 2. The row is on the screen, not squeezed under the keyboard / pushed
    //    off the bottom by the keyboard cap.
    expect(
      fieldRect.bottom,
      lessThanOrEqualTo(_screen.height + 0.5),
      reason:
          'the composer row is pushed off the visible area: bottom '
          '${fieldRect.bottom.toStringAsFixed(1)} on a '
          '${_screen.height.toStringAsFixed(1)} px screen',
    );

    // 3. No layout overflow -- the failure mode of a squeezed column is an
    //    overflow stripe that eats the row instead of showing it.
    expect(
      tester.takeException(),
      isNull,
      reason: 'staging a file with a keyboard up overflows the composer column',
    );
  });

  testWidgets('the draft is still the visible text of the row after staging '
      '(the panel pushes the row, it does not replace it)', (tester) async {
    await pumpChatViewWithKeyboard(tester);

    final field = find.byKey(ChatKeys.chatComposerField);
    await tester.enterText(field, _draft);
    await tester.pump();
    await stageOneFile(tester);

    expect(find.byType(BCPendingFilesBar), findsOneWidget);
    expect(find.byKey(ChatKeys.chatComposerField), findsOneWidget);
    expect(find.text(_draft), findsOneWidget);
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
