// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MEDIA-051: a genuine file-picker/portal FAILURE must be visibly
// distinguishable, in the app's own behavior, from the user's own decision
// to cancel the native file dialog.
//
// The real defect lives at the plugin boundary, not in this app's Dart:
// file_picker-10.3.10/lib/src/linux/file_picker_linux.dart's `pickFiles`
// calls the xdg-desktop-portal FileChooser's `OpenFile` over D-Bus, awaits
// the portal `Request`'s response, and at line 71-73 does
// `if (status != 0) { return null; }` — EVERY non-zero portal status
// (service missing/crashed/misconfigured/denied — not just the documented
// "user cancelled" code 1) collapses onto the same `null` a genuine cancel
// produces. By the time that value reaches `lib/barechat/ui/chat_view.dart`
// (`_pickFile`, ~line 1195), a portal failure and a user cancel are
// literally the same Dart value — no test running against the REAL Linux
// backend could ever tell them apart, because the plugin itself has
// already discarded the distinction. That collapse is the plugin's defect,
// not this app's, and is out of scope to fix here.
//
// What IS this app's to fix, and what this file pins, is what happens once
// the app's own code CAN observe a failure as a failure — e.g. after the
// third-phase fix teaches `_pickFile` to distinguish outcomes some other
// way (per requirements/audit/media_files.xml's gap for this ID), or simply
// what happens today if `FilePicker.platform.pickFiles` throws instead of
// silently returning null. `FilePicker.platform` is a settable
// PlatformInterface (see chat_view_pending_files_test.dart's
// `_FakeFilePicker` for the established pattern in this suite), so this
// substitutes a picker that reports a failure by throwing — a stand-in for
// "the picker told the app something went wrong" — and checks the app's
// reaction. A real user cancel is modelled separately, returning null
// exactly like today's real Linux backend does for both cancel AND
// portal-failure, so the second test also documents (rather than silently
// assumes) that a genuine cancel must keep producing no error output.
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

/// Stands in for a genuine picker/portal failure (service down, D-Bus
/// unreachable, permission denied, etc.) as an app-observable event —
/// something the real Linux backend cannot give us today (see this file's
/// header comment), but which the app must react to visibly once it can.
class _FailingFilePicker extends FilePicker {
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
    throw Exception(
      'org.freedesktop.portal.Error.Failed: '
      'file chooser portal unavailable',
    );
  }
}

/// A genuine user cancel: the native dialog was dismissed with nothing
/// picked. This is exactly the `null` file_picker_linux's real backend
/// returns for BOTH a cancel and (per this file's header comment) a portal
/// failure — used here only to pin the already-correct "cancel is silent"
/// half of the requirement, as a contrast to the failure test above.
class _CancelFilePicker extends FilePicker {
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
    return null;
  }
}

class _NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _roomId = '!doesnotexist:localhost';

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
        home: const BCChatView(roomId: _roomId),
      ),
    );
    await tester.pump(); // let L10n's deferred load resolve
    await tester.pump(const Duration(milliseconds: 500));
    // Pre-existing, unrelated AppBar leading overflow (see
    // chat_view_camera_test.dart's own doc comment) — not under test here.
    tester.takeException();
  }

  Future<void> browseFilesViaAttachSheet(WidgetTester tester) async {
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
    final browseButton = tester.widget<TextButton>(
      find.ancestor(of: browse, matching: find.byType(TextButton)).first,
    );
    browseButton.onPressed!();
    await tester.pump(const Duration(milliseconds: 300));
  }

  // covers: REQ-MEDIA-051
  group('BCChatView file picker failure vs cancel (REQ-MEDIA-051)', () {
    testWidgets(
      'a picker/portal FAILURE is surfaced to the user, not silently '
      'swallowed like a cancel',
      (tester) async {
        _PickerSeam.current = _FailingFilePicker();
        await pumpChatView(tester);
        await browseFilesViaAttachSheet(tester);

        // Today: _pickFile (chat_view.dart:1195) has no try/catch around
        // `FilePicker.platform.pickFiles(...)` at all — the thrown
        // exception propagates unhandled into the Future returned by the
        // ListTile's fire-and-forget onTap, which flutter_test's zone
        // captures for tester.takeException() instead of the app ever
        // seeing it. Assert BOTH that nothing crashes unhandled AND that
        // the user actually sees something — an unhandled-but-silently-
        // drained exception would be just as much a silent no-op, from the
        // user's point of view, as the pre-existing null-swallowing bug.
        final unexpected = tester.takeException();
        expect(
          unexpected,
          isNull,
          reason:
              'a file-picker failure must be caught and shown to the '
              'user, not left to propagate as an unhandled exception: '
              '$unexpected',
        );
        expect(
          find.byType(SnackBar),
          findsOneWidget,
          reason:
              'REQ-MEDIA-051: a genuine picker failure must be visibly '
              'reported (e.g. via the same showError/SnackBar mechanism '
              'used elsewhere in chat_view.dart), never look identical to '
              'a user cancel.',
        );
        expect(find.byType(BCPendingFilesBar), findsNothing);
      },
      // REQ-MEDIA-051: was reproduced 2026-08-28 against the unfixed app —
      // see this file's header comment. Fixed by ui/utils.dart's
      // pickFilesOrShowError, used at chat_view.dart's _pickFile call site.
    );

    testWidgets(
      'a genuine cancel (the picker returns null with nothing selected) '
      'produces no error message and stages nothing',
      (tester) async {
        _PickerSeam.current = _CancelFilePicker();
        await pumpChatView(tester);
        await browseFilesViaAttachSheet(tester);

        expect(tester.takeException(), isNull);
        expect(find.byType(SnackBar), findsNothing);
        expect(find.byType(BCPendingFilesBar), findsNothing);
      },
    );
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
