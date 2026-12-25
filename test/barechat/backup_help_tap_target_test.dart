// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Backup help icon must be at least 48x48 (Semantics rect).
import 'package:barechat/barechat/ui/backup_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('backup help icon is at least 48dp (Semantics rect)', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCBackupPage(),
      ),
    );
    await tester.pumpAndSettle();

    final helpIcon = findGlyph(BCIcons.help);
    expect(helpIcon, findsWidgets);

    final iconButton = find.ancestor(
      of: helpIcon.first,
      matching: find.byType(IconButton),
    );
    final semantics = tester.ensureSemantics();
    final rect = tester.getSemantics(iconButton.first).rect;
    final dpr = tester.view.devicePixelRatio;
    expect(rect.width / dpr, greaterThanOrEqualTo(48.0));
    expect(rect.height / dpr, greaterThanOrEqualTo(48.0));
    debugDefaultTargetPlatformOverride = null;
    semantics.dispose();
  });
}
