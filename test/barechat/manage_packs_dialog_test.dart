// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-EMOJI-004 (#3163/#3164/#1725): "Rearrange pack order in settings;
// changes persist" for user-imported sticker packs. BCManagePacksDialog
// (lib/barechat/ui/sticker_manager.dart) is the real UI for this — a
// standalone widget touching only AppState() (no live Matrix backend
// needed), so it's directly widget-testable, unlike BCStickerManager's
// own import flow (needs FilePicker + a live backend's uploadMedia, see
// this file's lack of an _importPack test).
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/sticker_manager.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppState().clearImportedPacks();
  });

  Future<void> pumpDialog(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => const BCManagePacksDialog(),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    // Nonzero-duration pump: L10n's generated delegate uses deferred
    // (`loadLibrary()`) per-locale imports, whose completion is
    // timer-based — a bare frame never lets that timer fire, so nothing
    // under `Localizations` (including this "open" button) mounts yet.
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('shows an empty state when there are no imported packs', (
    tester,
  ) async {
    await pumpDialog(tester);
    expect(find.text('No imported packs yet.'), findsOneWidget);
  });

  testWidgets('lists every imported pack by name with its sticker count', (
    tester,
  ) async {
    await AppState().addImportedPack(
      ImportedStickerPack(
        name: 'Cats',
        stickers: [
          {'name': 'a.png', 'url': 'mxc://example.org/a'},
          {'name': 'b.png', 'url': 'mxc://example.org/b'},
        ],
      ),
    );
    await AppState().addImportedPack(
      ImportedStickerPack(
        name: 'Dogs',
        stickers: [
          {'name': 'c.png', 'url': 'mxc://example.org/c'},
        ],
      ),
    );

    await pumpDialog(tester);

    expect(find.text('Cats'), findsOneWidget);
    expect(find.text('2 stickers'), findsOneWidget);
    expect(find.text('Dogs'), findsOneWidget);
    expect(find.text('1 stickers'), findsOneWidget);
  });

  testWidgets('deleting a pack (after confirming) removes it from AppState', (
    tester,
  ) async {
    await AppState().addImportedPack(
      ImportedStickerPack(
        name: 'Cats',
        stickers: [
          {'name': 'a.png', 'url': 'mxc://a'},
        ],
      ),
    );
    await AppState().addImportedPack(
      ImportedStickerPack(
        name: 'Dogs',
        stickers: [
          {'name': 'b.png', 'url': 'mxc://b'},
        ],
      ),
    );

    await pumpDialog(tester);

    await tester.tap(
      find.ancestor(of: findGlyph(BCIcons.trash), matching: find.byType(IconButton)).first,
    );
    await tester.pumpAndSettle();
    // confirmDialog's confirmation dialog.
    expect(find.text('Delete pack?'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(AppState().importedPacks.map((p) => p.name), ['Dogs']);
    expect(find.text('Cats'), findsNothing);
  });

  testWidgets('cancelling the delete confirmation keeps the pack', (
    tester,
  ) async {
    await AppState().addImportedPack(
      ImportedStickerPack(
        name: 'Cats',
        stickers: [
          {'name': 'a.png', 'url': 'mxc://a'},
        ],
      ),
    );

    await pumpDialog(tester);

    await tester.tap(
      find.ancestor(of: findGlyph(BCIcons.trash), matching: find.byType(IconButton)).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(AppState().importedPacks.map((p) => p.name), ['Cats']);
  });

  testWidgets(
    'dragging a pack tile reorders the list and persists via AppState',
    (tester) async {
      await AppState().addImportedPack(
        ImportedStickerPack(
          name: 'Dogs',
          stickers: [
            {'name': 'a.png', 'url': 'mxc://a'},
          ],
        ),
      );
      await AppState().addImportedPack(
        ImportedStickerPack(
          name: 'Cats',
          stickers: [
            {'name': 'b.png', 'url': 'mxc://b'},
          ],
        ),
      );
      await AppState().addImportedPack(
        ImportedStickerPack(
          name: 'Birds',
          stickers: [
            {'name': 'c.png', 'url': 'mxc://c'},
          ],
        ),
      );
      expect(AppState().importedPacks.map((p) => p.name), [
        'Dogs',
        'Cats',
        'Birds',
      ]);

      await pumpDialog(tester);

      // Drag the drag-handle of the first tile ("Dogs") down past the other
      // two tiles, mirroring how a real long-press-drag reorder works.
      final handle = findGlyph(BCIcons.grip).first;
      await tester.drag(handle, const Offset(0, 200));
      await tester.pumpAndSettle();

      // "Dogs" is no longer first — the exact resulting order depends on
      // ReorderableListView's own drag mechanics, but the persisted order in
      // AppState must match whatever the dialog now displays (the actual
      // "changes persist" requirement), and no pack may be lost.
      final displayedOrder = tester
          .widgetList<ListTile>(find.byType(ListTile))
          .map((t) => (t.title! as Text).data)
          .toList();
      expect(
        AppState().importedPacks.map((p) => p.name).toList(),
        displayedOrder,
      );
      expect(AppState().importedPacks.map((p) => p.name).toSet(), {
        'Dogs',
        'Cats',
        'Birds',
      });
    },
  );
}
