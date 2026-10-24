// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-059 (tablet-width follow-up to REQ-PLAT-048): the three simple
// input dialogs in dialogs.dart had never been checked at tablet-class
// widths for clipping/overflow. None of the three reads BareChatBackend()
// or does any I/O — each is a plain StatefulWidget holding
// TextEditingControllers — so no DI seam or backend init is needed; they
// are shown via showDialog(...) exactly as their real call sites do.
import 'package:barechat/barechat/ui/widgets/dialogs.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Widget appWithOpenButton(Widget Function(BuildContext) dialogBuilder) =>
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () =>
                    showDialog<void>(context: context, builder: dialogBuilder),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

  group('tablet-width dialog layout', () {
    // covers: REQ-PLAT-059
    group('REQ-PLAT-059: BCInputDialog', () {
      for (final size in const [Size(768, 1024), Size(1024, 600)]) {
        testWidgets(
          'renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            await tester.pumpWidget(
              appWithOpenButton(
                (context) =>
                    const BCInputDialog(title: 'Rename', label: 'New name'),
              ),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.text('Open'));
            await tester.pumpAndSettle();

            expect(find.byType(BCInputDialog), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );
      }
    });

    // covers: REQ-PLAT-059
    group('REQ-PLAT-059: BCCreateSpaceDialog', () {
      for (final size in const [Size(768, 1024), Size(1024, 600)]) {
        testWidgets(
          'renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            await tester.pumpWidget(
              appWithOpenButton((context) => const BCCreateSpaceDialog()),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.text('Open'));
            await tester.pumpAndSettle();

            expect(find.byType(BCCreateSpaceDialog), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );
      }
    });

    // covers: REQ-PLAT-059
    group('REQ-PLAT-059: BCCreateRoomDialog', () {
      for (final size in const [Size(768, 1024), Size(1024, 600)]) {
        testWidgets(
          'renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            await tester.pumpWidget(
              appWithOpenButton((context) => const BCCreateRoomDialog()),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.text('Open'));
            await tester.pumpAndSettle();

            expect(find.byType(BCCreateRoomDialog), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );
      }
    });
  });
}
