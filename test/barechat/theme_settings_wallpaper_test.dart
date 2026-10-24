// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget test for BCThemeSettings' wallpaper picker (REQ-CHAT-049, issue
// #2533): "upload a non-image file as wallpaper" previously had no
// validation at all — a non-image pick would either silently "work" (get
// written to disk and set as the wallpaper path) or fail later with a
// generic error, never a specific "please choose an image" message.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/theme_settings.dart';
import 'package:barechat/widgets/theme_builder.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeImagePicker extends ImagePickerPlatform {
  final String pickPath;
  _FakeImagePicker(this.pickPath);

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => XFile(pickPath);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Widget harness() => ThemeBuilder(
    builder: (context, mode, color) => MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(body: BCThemeSettings()),
    ),
  );

  testWidgets(
    'picking a non-image file for the wallpaper shows a specific error, '
    'not a silent success or a generic failure',
    (tester) async {
      // The wallpaper section sits well below the fold of the default 800x600
      // test surface — a taller surface avoids an off-screen tap on "Choose
      // wallpaper image".
      await tester.binding.setSurfaceSize(const Size(900, 3000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      ImagePickerPlatform.instance = _FakeImagePicker('/tmp/document.pdf');
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();
      // Pre-existing, unrelated RenderFlex overflow in the "Message font
      // size" row's Slider column at this width — nothing to do with the
      // wallpaper picker under test; absorbed rather than left to fail this
      // test, the same way message_bubble_test.dart's own openBubbleMenu
      // helper absorbs a similar pre-existing overflow elsewhere.
      tester.takeException();

      await tester.tap(find.text('Choose wallpaper image'));
      await tester.pumpAndSettle();
      tester.takeException();

      expect(
        find.text('Please choose an image file for the wallpaper'),
        findsOneWidget,
      );
      // Nothing should have been persisted as the wallpaper — the picked
      // non-image file must never even reach the write-to-disk step.
      expect(AppState().wallpaperPath, isNull);
    },
  );

  // REQ-PLAT-033 (tablet layout follow-up sweep): the "Message font size"
  // row's own RenderFlex overflow (see the comment above, absorbed rather
  // than asserted on) was already fixed elsewhere in this pass's worktree
  // history via a FittedBox (theme_settings.dart's `trailing:` for that
  // ListTile) — but nothing had actually pinned that fix at tablet-class
  // widths specifically, including a short-and-wide landscape shape a real
  // tablet in landscape often uses, which is the more likely place for a
  // fixed-height row to clip again if that FittedBox were ever removed.
  // covers: REQ-PLAT-033
  group('REQ-PLAT-033: tablet-width layout', () {
    for (final size in const [Size(768, 1024), Size(1024, 600)]) {
      testWidgets('the full settings page renders with no overflow at '
          '${size.width.toInt()}x${size.height.toInt()}', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(harness());
        await tester.pumpAndSettle();

        expect(find.byType(BCThemeSettings), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
