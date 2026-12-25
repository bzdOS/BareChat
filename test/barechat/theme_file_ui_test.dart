// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-025 (issues #1572, #2589): "User can customize app appearance
// via theme file configuration" — this covers the UI wiring (export/import
// buttons on the real, unmodified `BCThemeSettings` page) on top of
// test/barechat/theme_file_codec_test.dart's coverage of the pure JSON
// codec those buttons use.
//
// Export writes straight to a directory from `path_provider` (same pattern
// chat_view.dart's `_exportChat` already uses for exporting a room, not a
// file_picker "Save As" dialog); import uses `FilePicker.platform.pickFiles`
// (same pattern sticker_manager.dart's pack import already uses). Both
// platform interfaces are the standard federated-plugin kind with a public,
// mockable `.instance`/`.platform` setter, so this test fakes them rather
// than needing a native file dialog.
import 'dart:io';
import 'dart:typed_data';

import 'package:barechat/barechat/app/settings_keys.dart';
import 'package:barechat/barechat/app/theme_file_codec.dart';
import 'package:barechat/barechat/features/linux_file_picker.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/theme_settings.dart';
import 'package:barechat/widgets/theme_builder.dart';
import 'package:file_picker/file_picker.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.dir);
  final Directory dir;

  @override
  Future<String?> getApplicationDocumentsPath() async => dir.path;
  @override
  Future<String?> getDownloadsPath() async => dir.path;
}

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
    @Deprecated('unused') bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;

  // On Linux the app picks through LinuxFilePickerWithParent (a portal call),
  // not FilePicker.platform, so a fake must be installed at both seams.
  void installPicker(FilePicker fake) {
    FilePicker.platform = fake;
    LinuxFilePickerWithParent.debugPickerOverride = fake;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('barechat_theme_file_ui_test_');
    PathProviderPlatform.instance = _FakePathProvider(tmp);
  });

  tearDown(() async {
    LinuxFilePickerWithParent.debugPickerOverride = null;
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: ThemeBuilder(
          builder: (context, themeMode, primaryColor) =>
              const BCThemeSettings(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The export/import buttons sit near the bottom of BCThemeSettings'
  /// plain `ListView(children: [...])` — Flutter only mounts elements
  /// within the viewport + a cache extent, so reaching them needs a real
  /// scroll, same as test/barechat/theme_settings_keyboard_test.dart's
  /// header comment documents needing for the accent section on this same
  /// page. (That comment also documents a pre-existing overflow bug a few
  /// sections above the accent swatches that used to make any scroll past
  /// it throw — now fixed, see theme_settings.dart's "Message font size"
  /// ListTile trailing, wrapped in a FittedBox — so no exception-swallowing
  /// is needed here anymore, just a plain scroll.)
  Future<void> scrollToButton(WidgetTester tester, String label) async {
    await tester.scrollUntilVisible(
      find.widgetWithText(OutlinedButton, label),
      300,
      scrollable: find.byType(Scrollable),
    );
    // a card is built as one row of the list: built is not yet on screen
    await tester.ensureVisible(find.widgetWithText(OutlinedButton, label));
    await tester.pumpAndSettle();
  }

  /// `_exportTheme`/`_importTheme` do real, unawaited (from the test
  /// framework's perspective) `dart:io` work started by a button's
  /// `onPressed`. Its completion callback is scheduled back in
  /// flutter_test's own fake-async zone (that's where the tap happened), so
  /// after letting real time pass via `runAsync` we still need an ordinary
  /// `pump()` to let that now-ready callback actually run. How long the
  /// underlying write/read genuinely takes varies with real disk load, so
  /// this polls in short real increments (bounded total wait) rather than
  /// assuming one fixed delay is always enough.
  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() ready, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!ready() && DateTime.now().isBefore(deadline)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    }
  }

  // covers: REQ-THEME-025
  testWidgets('REQ-THEME-025: "Export theme to file" writes a real JSON '
      'file decodable by BCThemeFileData, containing the current settings', (
    tester,
  ) async {
    await pumpSettings(tester);

    await scrollToButton(tester, 'Export theme to file');
    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Export theme to file'),
    );
    await tester.pumpAndSettle();
    await pumpUntil(
      tester,
      () => find.textContaining('Theme exported to').evaluate().isNotEmpty,
    );

    // A user-facing confirmation with the real path was shown, before it
    // has a chance to auto-dismiss (checked right as pumpUntil found it,
    // not after any further pump).
    expect(find.textContaining('Theme exported to'), findsOneWidget);

    final written = tmp
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.json'))
        .toList();
    expect(
      written,
      hasLength(1),
      reason: 'expected exactly one exported theme file',
    );

    final data = BCThemeFileData.decode(written.first.readAsStringSync());
    // Defaults for a freshly-mocked SharedPreferences: system mode, no
    // accent override, no OLED/compact/reduced-animations, default font
    // size, default (0) chat background.
    expect(data.mode, 'system');
    expect(data.oled, isFalse);
    expect(data.compact, isFalse);
    expect(data.accent, isNull);
    expect(data.chatBackground, 0);
  });

  // covers: REQ-THEME-025
  testWidgets('REQ-THEME-025: "Import theme from file" applies a picked '
      'file\'s settings through the same setters the UI controls use', (
    tester,
  ) async {
    const imported = BCThemeFileData(
      mode: 'dark',
      oled: true,
      compact: true,
      reduceAnimations: true,
      fontSize: 18.0,
      accent: 0xFF00ACC1, // "Cyan" preset
      chatBackground: 0xFF263238,
    );
    final bytes = Uint8List.fromList(imported.encode().codeUnits);
    installPicker(
      _FakeFilePicker(
        FilePickerResult([
          PlatformFile(name: 'theme.json', size: bytes.length, bytes: bytes),
        ]),
      ),
    );

    await pumpSettings(tester);
    await scrollToButton(tester, 'Import theme from file');
    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Import theme from file'),
    );
    await tester.pumpAndSettle();

    expect(find.text('Theme imported'), findsOneWidget);

    // Re-persisted through AppState/ThemeController exactly like the UI's
    // own toggles would — verified via SharedPreferences, the same store
    // AppState.init()/ThemeController._loadData read back on next launch.
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(SettingKeys.oledMode), isTrue);
    expect(prefs.getBool(SettingKeys.compactMode), isTrue);
    expect(prefs.getBool(SettingKeys.reduceAnimations), isTrue);
    expect(prefs.getDouble(SettingKeys.fontSize), 18.0);
    expect(prefs.getInt('primary_color'), 0xFF00ACC1);
    expect(prefs.getString(PrefKeys.themeMode), 'dark');
  });

  // covers: REQ-THEME-025
  testWidgets('REQ-THEME-025: importing a corrupt file shows an error and '
      'does not change any persisted setting', (tester) async {
    final bytes = Uint8List.fromList('not a valid theme file'.codeUnits);
    installPicker(
      _FakeFilePicker(
        FilePickerResult([
          PlatformFile(name: 'theme.json', size: bytes.length, bytes: bytes),
        ]),
      ),
    );

    await pumpSettings(tester);
    await scrollToButton(tester, 'Import theme from file');
    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Import theme from file'),
    );
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Not a valid BareChat theme file'),
      findsOneWidget,
    );
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getBool(SettingKeys.oledMode),
      isNull,
      reason: 'nothing should have been persisted',
    );
  });
}
