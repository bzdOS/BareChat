// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MEDIA-052: on a desktop platform with no registered camera delegate
// (real Linux/Windows builds — see requirements/audit/media_files.xml's gap
// for this ID), the "Camera" attachment option must never be a capability
// the app offers and then crashes on. Two acceptable resolutions, tested
// together here: either the option is not offered at all (the
// `ShareIntentHandler.isSupported`/`GalleryIntegration.isSupported`
// precedent — check a capability before offering it), or, if it is kept,
// tapping it must produce a handled, user-visible message rather than an
// unhandled exception.
//
// This test uses the REAL `image_picker_linux` backend
// (`ImagePickerLinux`, from `package:image_picker_linux`, already resolved
// as a transitive dependency of `image_picker` in this project — see
// pubspec.lock), with no `cameraDelegate` set — exactly BareChat's actual
// production configuration on Linux (`grep -rn cameraDelegate lib/` finds
// nothing anywhere in this app). No fake/mock stands in for the picker
// itself: `ImagePickerLinux.getImageFromSource(source: ImageSource.camera)`
// really does throw the real `StateError`
// ("...requires a "cameraDelegate" in order to use ImageSource.camera")
// straight from `image_picker_platform_interface`'s
// `CameraDelegatingImagePickerPlatform`, in-process, with no platform
// channel involved — see that package's
// `lib/src/platform_interface/image_picker_platform.dart`.
//
// `chat_view.dart`'s `_pickCamera` (~line 954) calls `ImagePicker()`
// directly with no injectable seam, so this sets the real
// `ImagePickerPlatform.instance` globally rather than overriding a
// constructor parameter (chat_view_camera_test.dart's own
// `_FakeCameraImagePickerPlatform` does the same kind of global
// substitution, for a *successful* capture instead).
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_linux/image_picker_linux.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;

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

  void drainKnownUnrelatedError(WidgetTester tester) {
    final e = tester.takeException();
    if (e == null) return;
    expect(
      e.toString(),
      contains('RenderFlex overflowed'),
      reason: 'Unexpected exception during BCChatView pump: $e',
    );
  }

  // covers: REQ-MEDIA-052
  testWidgets(
    'the attach sheet\'s Camera option is not offered on a camera-delegate-'
    'less desktop backend, or, if offered, tapping it does not crash '
    'unhandled and shows the user something',
    (tester) async {
      // The real desktop plugin BareChat actually ships with — no
      // cameraDelegate, exactly as `grep -rn cameraDelegate lib/` confirms
      // for this whole app.
      ImagePickerPlatform.instance = ImagePickerLinux();
      RecordPlatform.instance = _NoopRecordPlatform();

      expect(
        ImagePickerPlatform.instance.supportsImageSource(ImageSource.camera),
        isFalse,
        reason:
            'sanity check: the real Linux backend with no cameraDelegate '
            'must report camera as unsupported — if this ever becomes true, '
            'this test needs revisiting',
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

      final attach = find.byKey(ChatKeys.chatComposerAttachFile);
      expect(attach, findsOneWidget);
      await tester.tap(attach);
      await tester.pump(const Duration(milliseconds: 300));

      final cameraTiles = find.ancestor(
        of: find.text('Camera'),
        matching: find.byType(ListTile),
      );

      if (cameraTiles.evaluate().isEmpty) {
        // The capability is correctly not offered at all on this backend —
        // one of the two acceptable resolutions. Nothing more to check.
        return;
      }

      // The option IS offered (today's actual behavior): tapping it must
      // not crash unhandled, and the user must see something.
      final tile = tester.widget<ListTile>(cameraTiles);
      tile.onTap!();

      // Real, un-faked plugin call: needs a real event-loop turn, same
      // reasoning as chat_view_camera_test.dart's own tapCameraTile helper.
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (DateTime.now().isBefore(deadline)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        if (find.byType(SnackBar).evaluate().isNotEmpty) break;
        if (tester.takeException() != null) break;
      }

      final unexpected = tester.takeException();
      expect(
        unexpected,
        isNull,
        reason:
            'REQ-MEDIA-052: tapping Camera on a camera-delegate-less '
            'desktop backend must not let a StateError propagate as an '
            'unhandled exception. Got: $unexpected',
      );
      expect(
        find.byType(SnackBar),
        findsOneWidget,
        reason:
            'REQ-MEDIA-052: if the Camera option is kept, a failure '
            'must produce a handled, user-visible message (e.g. via the '
            'showError/SnackBar mechanism already used elsewhere in '
            'chat_view.dart), not a silent/invisible failure.',
      );
    },
    // REQ-MEDIA-052: was reproduced against the unfixed app — chat_view.
    // dart's _pickCamera (~954) had no platform guard and no try/catch.
    // Fixed: the attach sheet now hides "Camera" when
    // ImagePicker().supportsImageSource(ImageSource.camera) is false
    // (BCMediaSheet.showCamera), and _pickCamera itself also catches any
    // remaining failure and shows it via showError.
  );
}
