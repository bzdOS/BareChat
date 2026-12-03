// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-048 (tablet listing/coverage follow-up to REQ-PLAT-033/048):
// BCSpaceBrowser had never been checked at tablet-class widths for
// clipping/overlap, and could not be pumped at all before this — unlike
// BCRoomDirectory/BCBackupPage (whose own `_load()` keeps every backend call
// inside a try/catch), BCSpaceBrowser's `build()` reads `_backend.rooms`
// (barechat_backend.dart's `_sync.rooms`, backed by a `late` field) with no
// try/catch around it at all, on the very first frame — so an uninitialized
// BareChatBackend() throws a LateInitializationError from `build()` itself,
// not from `_load()`, and no widget test here had ever supplied a backend to
// avoid it.
//
// The DI seam used is the one this codebase already established for this
// exact problem, not a new one: `BareChatBackend.injectTestBackend(mock)`
// (barechat_backend.dart's `@visibleForTesting` seam) with a `MockMatrixBackend`
// (test/mocks/mock_matrix_backend.dart, mocktail) — the same seam
// test/barechat/devices_page_test.dart's `BCSasVerificationDialog` group and
// test/barechat/backup_page_test.dart's REQ-E2EE-011 group already use to
// mount a real, otherwise backend-dependent screen.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/space_browser.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../mocks/mock_matrix_backend.dart';

const _spaceId = '!space:s.org';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BCSpaceBrowser', () {
    late MockMatrixBackend mock;

    setUp(() {
      mock = MockMatrixBackend();
      mock.fakeLogin('tester', 'https://s.org');
      // A few unjoined children with varying name lengths (one deliberately
      // long) — `_backend.rooms` (this mock's own SyncUseCase, freshly
      // constructed by injectTestBackend) starts empty, so every child here
      // renders in the "not yet joined" section, which is exactly the real
      // per-row layout (avatar + name + join button) this requirement's own
      // "no UI element is clipped" goal is about.
      when(() => mock.getSpaceChildren(_spaceId)).thenAnswer(
        (_) async => const [
          BCSpaceChild(roomId: '!short:s.org'),
          BCSpaceChild(roomId: '!long:s.org'),
          BCSpaceChild(roomId: '!third:s.org'),
        ],
      );
      when(() => mock.getMembers(_spaceId)).thenAnswer((_) async => []);
      // `_load()` reads the space's own room record (for the manage rights)
      // before the child names; an unstubbed mock call would throw there and
      // the screen would show its error text instead of the child list.
      when(() => mock.getRoom(_spaceId)).thenAnswer((_) async => null);
      when(
        () => mock.getStateEvent('!short:s.org', 'm.room.name'),
      ).thenAnswer((_) async => '{"name": "Design"}');
      when(() => mock.getStateEvent('!long:s.org', 'm.room.name')).thenAnswer(
        (_) async =>
            '{"name": "A Genuinely Extremely Long Room Name That Keeps Going On And On Forever And Ever"}',
      );
      when(
        () => mock.getStateEvent('!third:s.org', 'm.room.name'),
      ).thenAnswer((_) async => '{"name": "Engineering Announcements"}');
      BareChatBackend.injectTestBackend(mock);
    });

    tearDown(() => BareChatBackend.resetBackend());

    testWidgets('mounts via the injected mock backend without crashing', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCSpaceBrowser(spaceId: _spaceId),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(BCSpaceBrowser), findsOneWidget);
      expect(find.text('Design'), findsOneWidget);
      expect(
        find.text(
          'A Genuinely Extremely Long Room Name That Keeps Going On And On Forever And Ever',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    // covers: REQ-PLAT-048
    group('REQ-PLAT-048: tablet-width layout', () {
      for (final size in const [Size(768, 1024), Size(1024, 600)]) {
        testWidgets(
          'renders its space-child list with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            await tester.pumpWidget(
              const MaterialApp(
                localizationsDelegates: L10n.localizationsDelegates,
                supportedLocales: L10n.supportedLocales,
                home: BCSpaceBrowser(spaceId: _spaceId),
              ),
            );
            await tester.pumpAndSettle();

            expect(find.byType(BCSpaceBrowser), findsOneWidget);
            expect(
              find.text(
                'A Genuinely Extremely Long Room Name That Keeps Going On And On Forever And Ever',
              ),
              findsOneWidget,
            );
            expect(tester.takeException(), isNull);
          },
        );
      }
    });
  });
}
