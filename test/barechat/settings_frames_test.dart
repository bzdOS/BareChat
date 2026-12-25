// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Renders BCUserSettings to PNG frames in the states a user meets (phone ru,
// scrolled in steps, desktop, tablet, server unreachable, loading, account
// entries) and checks behaviour on every one: no layout overflow, key controls
// present, tap targets of the main buttons at least 48 px tall, content width
// capped on wide screens. Frames go to $SETTINGS_FRAMES_DIR when it is set.
// ignore_for_file: unnecessary_lambdas

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/barechat/ui/widgets/settings_shell.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show ByteData, FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final outDir = Platform.environment['SETTINGS_FRAMES_DIR'];
  final en = L10nEn();

  setUpAll(() async {
    if (outDir == null) return;
    final fonts =
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
    for (final pair in [
      ['Roboto', 'Roboto-Regular.ttf'],
      ['MaterialIcons', 'MaterialIcons-Regular.otf'],
    ]) {
      final f = File('$fonts/${pair[1]}');
      final loader = FontLoader(pair[0])
        ..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
      await loader.load();
    }
  });

  Future<void> shoot(WidgetTester tester, GlobalKey key, String name) async {
    if (outDir == null) return;
    late List<int> bytes;
    await tester.runAsync(() async {
      final ro =
          key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await ro.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      bytes = data!.buffer.asUint8List();
      image.dispose();
    });
    final d = Directory(outDir)..createSync(recursive: true);
    File('${d.path}/$name.png').writeAsBytesSync(bytes);
  }

  MockMatrixBackend setup({required bool server}) {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://matrix.example.org');
    if (server) {
      when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
      when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
      when(
        () => mock.listCustomProfileFields(),
      ).thenAnswer((_) async => <Map<String, String>>[]);
    } else {
      when(
        () => mock.getOwnDisplayName(),
      ).thenAnswer((_) => Completer<String>().future);
      when(
        () => mock.getOwnAvatarUrl(),
      ).thenAnswer((_) => Completer<String>().future);
      when(
        () => mock.listCustomProfileFields(),
      ).thenAnswer((_) => Completer<List<Map<String, String>>>().future);
    }
    BareChatBackend.injectTestBackend(mock);
    addTearDown(BareChatBackend.resetBackend);
    return mock;
  }

  Future<GlobalKey> mount(
    WidgetTester tester,
    Size size, {
    Locale locale = const Locale('en'),
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // Deferred l10n: load the locale for real before mounting.
    await tester.runAsync(() => L10n.delegate.load(locale));
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: RepaintBoundary(key: key, child: const BCUserSettings()),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    return key;
  }

  Future<void> drain(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 60));
  }

  void expectNoOverflow(WidgetTester tester) {
    expect(tester.takeException(), isNull);
  }

  // The visible, tappable buttons of the settings body must be >= 48 px.
  void expectButtonsTall(WidgetTester tester) {
    for (final type in [FilledButton, OutlinedButton, TextButton]) {
      for (final e in find.byType(type).evaluate()) {
        final box = e.renderObject! as RenderBox;
        if (!box.attached || !box.hasSize) continue;
        // Skip offstage / scrolled-away buttons that were not laid out.
        expect(
          box.size.height,
          greaterThanOrEqualTo(48),
          reason: '$type "${e.widget}" is shorter than 48 px',
        );
      }
    }
  }

  Finder scrollable() => find.byType(Scrollable).first;

  testWidgets('a: phone 400x800 ru, top', (tester) async {
    setup(server: true);
    final key = await mount(
      tester,
      const Size(400, 800),
      locale: const Locale('ru'),
    );
    await shoot(tester, key, 'a_phone_ru_top');
    expectNoOverflow(tester);
    expect(find.byType(Scrollable), findsWidgets);
    expectButtonsTall(tester);
    await drain(tester);
  });

  testWidgets('b: phone 400x800 ru, scrolled in steps to the bottom', (
    tester,
  ) async {
    setup(server: true);
    final key = await mount(
      tester,
      const Size(400, 800),
      locale: const Locale('ru'),
    );
    final pos = tester.state<ScrollableState>(scrollable()).position;
    var i = 0;
    while (true) {
      await shoot(
        tester,
        key,
        'b_phone_ru_scroll_${i.toString().padLeft(2, '0')}',
      );
      expectNoOverflow(tester);
      expectButtonsTall(tester);
      if (pos.pixels >= pos.maxScrollExtent - 0.5 || i > 30) break;
      pos.jumpTo((pos.pixels + 600).clamp(0, pos.maxScrollExtent));
      await tester.pump(const Duration(milliseconds: 100));
      i++;
    }
    await tester.pump(const Duration(milliseconds: 100));
    expect(pos.maxScrollExtent - pos.pixels, lessThan(60));
    // The last control of the page (sign out) is reachable at the bottom.
    expect(findGlyph(BCIcons.logout), findsWidgets);
    await drain(tester);
  });

  testWidgets('c: desktop 1280x720 en, content width capped', (tester) async {
    setup(server: true);
    final key = await mount(tester, const Size(1280, 720));
    await shoot(tester, key, 'c_desktop_en');
    expectNoOverflow(tester);
    expectButtonsTall(tester);
    for (final e in find.byType(FilledButton).evaluate()) {
      final box = e.renderObject! as RenderBox;
      expect(
        box.size.width,
        lessThanOrEqualTo(640),
        reason: 'button stretches across the wide screen',
      );
    }
    final tf = find.byType(TextField);
    if (tf.evaluate().isNotEmpty) {
      expect(tester.getSize(tf.first).width, lessThanOrEqualTo(640));
    }
    await drain(tester);
  });

  testWidgets('d: tablet 834x1112', (tester) async {
    setup(server: true);
    final key = await mount(tester, const Size(834, 1112));
    await shoot(tester, key, 'd_tablet_en');
    expectNoOverflow(tester);
    expectButtonsTall(tester);
    final tf = find.byType(TextField);
    if (tf.evaluate().isNotEmpty) {
      expect(tester.getSize(tf.first).width, lessThanOrEqualTo(640));
    }
    await drain(tester);
  });

  testWidgets('e: server unreachable', (tester) async {
    setup(server: false);
    final key = await mount(tester, const Size(400, 800));
    await tester.pump(const Duration(seconds: 40));
    await tester.pump(const Duration(milliseconds: 100));
    await shoot(tester, key, 'e_offline_en');
    expectNoOverflow(tester);
    // Local rows stay usable while the server does not answer.
    expect(find.text(en.userSettingsDisplayNameLabel), findsWidgets);
    expectButtonsTall(tester);
    await drain(tester);
  });

  testWidgets('f: loading state', (tester) async {
    setup(server: false);
    final key = await mount(tester, const Size(400, 800));
    await shoot(tester, key, 'f_loading_en');
    expectNoOverflow(tester);
    expect(find.text(en.userSettingsDisplayNameLabel), findsWidgets);
    await drain(tester);
  });

  testWidgets('g: password change and multi-account entries visible', (
    tester,
  ) async {
    setup(server: true);
    final key = await mount(tester, const Size(400, 800));
    final pw = find.text(en.changePassword);
    await tester.scrollUntilVisible(pw, 300, scrollable: scrollable());
    await tester.pump(const Duration(milliseconds: 100));
    await shoot(tester, key, 'g_password_entry_en');
    expect(pw, findsOneWidget);
    final add = find.text(en.addAccount);
    await tester.scrollUntilVisible(add, -300, scrollable: scrollable());
    await tester.pump(const Duration(milliseconds: 100));
    await shoot(tester, key, 'g_add_account_entry_en');
    expect(add, findsWidgets);
    expectNoOverflow(tester);
    expectButtonsTall(tester);
    // The password and language rows start on the page's left edge, like the
    // buttons (no extra 16 px inset).
    final left = tester
        .getTopLeft(
          find.ancestor(of: add, matching: find.byType(OutlinedButton)),
        )
        .dx;
    Finder plate(BCGlyph icon) => find.ancestor(
      of: findGlyph(icon),
      matching: find.byType(BCSettingsPlate),
    );
    final lang = plate(BCIcons.globe);
    await tester.scrollUntilVisible(lang, -300, scrollable: scrollable());
    expect(tester.getTopLeft(lang).dx, closeTo(left, 1));
    final pwIcon = plate(BCIcons.key);
    await tester.scrollUntilVisible(pwIcon, 300, scrollable: scrollable());
    expect(tester.getTopLeft(pwIcon).dx, closeTo(left, 1));
    await drain(tester);
  });

  testWidgets('avatar: no Remove avatar entry when the user has no avatar', (
    tester,
  ) async {
    setup(server: true); // getOwnAvatarUrl answers '' = none set
    await mount(tester, const Size(400, 800));
    expect(find.text(en.userSettingsRemoveAvatar), findsNothing);
    await drain(tester);
  });

  testWidgets('accounts: caption sits clear of the Add account button', (
    tester,
  ) async {
    setup(server: true);
    await mount(tester, const Size(400, 800));
    final add = find.text(en.addAccount);
    await tester.scrollUntilVisible(add, 300, scrollable: scrollable());
    final cap = find.text(en.userSettingsManageAccountsSessions);
    await tester.scrollUntilVisible(cap, 100, scrollable: scrollable());
    final btn = find.ancestor(of: add, matching: find.byType(OutlinedButton));
    final gap = tester.getTopLeft(cap).dy - tester.getBottomLeft(btn).dy;
    expect(gap, greaterThanOrEqualTo(8));
    await drain(tester);
  });
}
