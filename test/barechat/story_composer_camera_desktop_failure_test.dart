// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MEDIA-052: same defect as chat_view_camera_desktop_failure_test.dart's
// (read that file's header for the full explanation), reproduced at
// StoryComposerPage's own unguarded camera call site instead —
// `story_composer.dart`'s `_pickImage` (~line 157-159) defaults to
// `(source) => ImagePicker().pickImage(source: source)` with no override
// supplied in production and no surrounding try/catch, invoked from
// `_pickMedia` (~199), and the "Take Photo" button (~338,
// `Key('story_pick_camera')`) calls `_pickMedia(isVideo: false, source:
// ImageSource.camera)` unconditionally on every platform.
//
// This test does not pass `pickImageOverride` (the seam
// story_composer_test.dart's own fakes use for a *successful* pick), so the
// real production path — `ImagePicker().pickImage` ->
// `ImagePickerPlatform.instance.getImageFromSource` — actually runs. As in
// the chat_view sibling test, `ImagePickerPlatform.instance` is set to the
// REAL `image_picker_linux` package's `ImagePickerLinux()` with no
// `cameraDelegate`, exactly BareChat's real desktop configuration — no fake
// stands in for the picker itself; the `StateError` it throws is the real
// one from `image_picker_platform_interface`.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/story_composer.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_linux/image_picker_linux.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Minimal fake — this test never expects postStory/ensureStoryRoom to be
/// reached (the camera pick itself fails before any of that), so both
/// throw if unexpectedly called rather than silently returning something.
class _UnusedStoryPoster implements StoryPoster {
  @override
  Future<String?> ensureStoryRoom() {
    throw StateError('ensureStoryRoom should not be reached in this test');
  }

  @override
  Future<String?> postStory(
    String roomId,
    List<int> bytes,
    String mimeType,
    String storyMediaMsgtype, {
    String? filename,
    String overlayText = '',
    double overlayDx = -1.0,
    double overlayDy = -1.0,
  }) {
    throw StateError('postStory should not be reached in this test');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppState().setBool(SettingKeys.storiesEnabled, true);
  });

  // covers: REQ-MEDIA-052
  testWidgets(
    'the "Take Photo" option is not offered on a camera-delegate-less '
    'desktop backend, or, if offered, tapping it does not crash unhandled '
    'and shows the user something',
    (tester) async {
      // BareChat's actual production Linux configuration: no cameraDelegate
      // anywhere (`grep -rn cameraDelegate lib/` finds nothing).
      ImagePickerPlatform.instance = ImagePickerLinux();

      expect(
        ImagePickerPlatform.instance.supportsImageSource(ImageSource.camera),
        isFalse,
        reason:
            'sanity check: the real Linux backend with no cameraDelegate '
            'must report camera as unsupported — if this ever becomes true, '
            'this test needs revisiting',
      );

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: StoryComposerPage(poster: _UnusedStoryPoster()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();

      final cameraButton = find.byKey(const Key('story_pick_camera'));
      if (cameraButton.evaluate().isEmpty) {
        // The capability is correctly not offered at all on this backend —
        // one of the two acceptable resolutions. Nothing more to check.
        return;
      }

      await tester.tap(cameraButton);

      // Real, un-faked plugin call: needs a real event-loop turn (same
      // reasoning as chat_view_camera_test.dart's own tapCameraTile helper
      // and this file's chat_view sibling).
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (DateTime.now().isBefore(deadline)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        if (tester.takeException() != null) break;
      }

      final unexpected = tester.takeException();
      expect(
        unexpected,
        isNull,
        reason:
            'REQ-MEDIA-052: tapping "Take Photo" on a camera-delegate-'
            'less desktop backend must not let a StateError propagate as '
            'an unhandled exception. Got: $unexpected',
      );

      // story_composer.dart's own established error-display convention
      // (see its `_error` field / the Text styled with
      // colorScheme.error, e.g. after a failed postStory) — checked
      // structurally (an error-colored Text exists) rather than pinned to
      // exact wording, since the fix's message text isn't dictated here.
      final errorColor = Theme.of(
        tester.element(find.byType(StoryComposerPage)),
      ).colorScheme.error;
      final errorTexts = find.byWidgetPredicate((widget) {
        return widget is Text && widget.style?.color == errorColor;
      });
      expect(
        errorTexts,
        findsWidgets,
        reason:
            'REQ-MEDIA-052: if "Take Photo" is kept, a failure must '
            'produce a handled, user-visible message via this file\'s own '
            'existing _error/error-colored Text convention, not a silent '
            'failure.',
      );
    },
    // REQ-MEDIA-052: was reproduced against the unfixed app — story_
    // composer.dart's _pickImage/_pickMedia (~157-199) had no platform
    // guard and no try/catch. Fixed: "Take Photo" is now hidden when
    // `_cameraSupported` (ImagePicker().supportsImageSource(ImageSource.
    // camera)) is false, and _pickMedia itself also catches any remaining
    // failure and sets _error via friendlyError.
  );
}
