// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// On the Windows guest the UIA tree collapsed right after 25 mouse-wheel
// scroll-downs on the room settings screen (the engine's ui::AXTree rejected
// an update and kept a broken tree). This test scrolls the real screen in a
// guest-sized window, down and back up, and requires the AxTreeModel (rules
// R1-R4 + reachability, see support/semantics_update_spy.dart) to report no
// violation for any update.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/room_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/semantics_update_spy.dart';

const _roomId = '!room:example.org';

class _FakeBackend implements MatrixBackend {
  @override
  String? get userId => '@a:example.org';
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', membership: BCMembership.join);
  @override
  Future<List<BCUser>> getMembers(String roomId) async => [];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.isGetter) return null;
    return Future<dynamic>.value(null);
  }
}

void main() {
  final spy = SpyTestBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  Set<int> idsWithIdentifier(String identifier) => {
    for (final n in spy.model.nodes.values)
      if (n.identifier == identifier) n.id,
  };

  testWidgets('scrolling room settings down and up keeps the AX tree valid', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(1000, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    BareChatBackend.injectTestBackend(_FakeBackend());
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCRoomSettings(roomId: _roomId),
      ),
    );
    await tester.pumpAndSettle();

    final listRect = tester.getRect(find.byType(ListView).first);
    // The list builds lazily: the button is below the fold, so it is not in
    // the widget tree nor in the AX tree yet (the guest saw 34 nodes without it).
    expect(find.text('Enable encryption', skipOffstage: false), findsNothing);
    final startIds = idsWithIdentifier(RoomSettingsIds.enableEncryption);
    expect(startIds, isEmpty);
    // ignore: avoid_print
    print(
      'start: model nodes=${spy.model.nodes.length} '
      'enableEncryption in AX tree: ${startIds.isNotEmpty}',
    );

    spy.model.violations.clear();
    final firstUpdate = spy.recorded.length;

    Future<void> wheel(double dy, int steps, String name) async {
      final pointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(pointer.hover(listRect.center));
      final from = spy.recorded.length;
      for (var i = 0; i < steps; i++) {
        await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      final sizes = [for (final u in spy.recorded.sublist(from)) u.length];
      // ignore: avoid_print
      print(
        '$name: updates=${sizes.length} nodes per update=$sizes '
        'violations=${spy.model.violations.length} '
        '${[
          for (final r in ['R1', 'R2', 'R3', 'R4', 'REACH']) '$r=${spy.model.byRule(r).length}',
        ].join(' ')}',
      );
      for (final v in spy.model.violations) {
        // ignore: avoid_print
        print('  $v');
      }
      if (spy.model.violations.isNotEmpty) {
        final k = spy.model.violations.first.updateIndex;
        for (final i in [k - 1, k, k + 1]) {
          if (i < 0 || i >= spy.recorded.length) continue;
          // ignore: avoid_print
          print(
            '  DUMP update #$i: ${[for (final n in spy.recorded[i]) '${n.id}${n.label.isEmpty ? '' : '"${n.label}"'}[tp=${n.traversalParent}]->${n.children}'].join(' ')}',
          );
        }
      }
    }

    await wheel(120, 25, 'down x25');
    expect(
      idsWithIdentifier(RoomSettingsIds.enableEncryption),
      isNotEmpty,
      reason: 'after scrolling down the button is in the AX tree',
    );
    await wheel(-120, 25, 'up x25');
    // ignore: avoid_print
    print(
      'updates total since first scroll: ${spy.recorded.length - firstUpdate}',
    );
    expect(
      spy.model.violations.map((v) => v.toString()).toList(),
      isEmpty,
      reason: 'engine-rule violations while scrolling room settings',
    );
    handle.dispose();
  });
}
