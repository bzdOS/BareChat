// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The @mention list and the profile sheet show the local member list at once
// and the full list after it: the shared helper is tested directly, and the
// real chat view's profile sheet is pumped with a slow full read.
import 'dart:async';

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'b3_chat_view_harness.dart';

class _Backend extends MockMatrixBackend implements LocalMembersSource {
  final events = <String>[];

  @override
  Future<List<BCUser>> getMembers(String roomId) async {
    events.add('full');
    return [BCUser('@a:s.org'), BCUser('@b:s.org')];
  }

  @override
  Future<List<BCUser>> getMembersLocal(String roomId) async {
    events.add('local');
    return [BCUser('@a:s.org')];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
    await BareChatBackend().init();
  });

  test('local result is delivered before the full one, and both arrive', () async {
    final b = _Backend();
    final seen = <int>[];
    await readMembersLocalThenFull(
      local: () => roomMembersLocal(b, '!r'),
      full: () => b.getMembers('!r'),
      onMembers: (m) {
        b.events.add('show${m.length}');
        seen.add(m.length);
      },
    );
    expect(b.events, ['local', 'show1', 'full', 'show2']);
    expect(seen, [1, 2]);
  });

  test('a failing local read does not block the full list', () async {
    final seen = <int>[];
    await readMembersLocalThenFull(
      local: () async => throw StateError('no store'),
      full: () async => [BCUser('@a:s.org')],
      onMembers: (m) => seen.add(m.length),
    );
    expect(seen, [1]);
  });

  testWidgets('the profile sheet shows the local member at once, before the '
      'full read answers, then takes the full list', (tester) async {
    final full = Completer<List<BCUser>>();
    final backend = B3ChatBackend(
      membersLocal: (_) async => [
        BCUser('@bob:localhost', displayName: 'Bob from local'),
      ],
      members: (_) => full.future,
    );
    await pumpB3ChatView(tester, backend);
    final localBefore = backend.localCalls;
    final fullBefore = backend.fullCalls;

    await tester.tap(find.byTooltip(
      L10nEn().chatViewAvatarTapToViewProfile('Bob'),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(backend.localCalls, localBefore + 1);
    expect(backend.fullCalls, fullBefore + 1);
    expect(full.isCompleted, isFalse, reason: 'the full read is still pending');
    expect(find.text('Bob from local'), findsOneWidget,
        reason: 'the sheet renders from the local list alone');

    full.complete([BCUser('@bob:localhost', displayName: 'Bob from full')]);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Bob from full'), findsOneWidget);
    expect(find.text('Bob from local'), findsNothing);
  });
}
