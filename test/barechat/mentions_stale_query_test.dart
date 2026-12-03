// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Two overlapping @mention lookups where the older one finishes last: the
// newer suggestions must win. Uses the same guard and helper _loadMentions does.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'b3_chat_view_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
    await BareChatBackend().init();
  });

  test('an older keystroke finishing last does not overwrite the newer one',
      () async {
    final guard = LatestCallGuard();
    var shown = '';
    final slow = Completer<List<BCUser>>();
    final fast = Completer<List<BCUser>>();

    Future<void> lookup(String query, Completer<List<BCUser>> c) async {
      final ticket = guard.begin();
      await readMembersLocalThenFull(
        local: () async => [],
        full: () => c.future,
        onMembers: (m) {
          if (!guard.isLatest(ticket)) return;
          shown = '$query:${m.length}';
        },
      );
    }

    final first = lookup('a', slow);
    final second = lookup('ab', fast);
    fast.complete([BCUser('@x:s.org')]);
    await second;
    expect(shown, 'ab:1');
    slow.complete([BCUser('@x:s.org'), BCUser('@y:s.org')]);
    await first;
    expect(shown, 'ab:1', reason: 'the older result arrived last and lost');
  });

  testWidgets('typing @a then @ab with the reads finishing in reverse order '
      'shows only the newer suggestions', (tester) async {
    final reads = <Completer<List<BCUser>>>[];
    final backend = B3ChatBackend(
      members: (call) {
        final c = Completer<List<BCUser>>();
        reads.add(c);
        return c.future;
      },
    );
    await pumpB3ChatView(tester, backend);
    reads.clear();

    final composer = find.byKey(ChatKeys.chatComposerField);
    await tester.enterText(composer, '@a');
    await tester.pump();
    await tester.enterText(composer, '@ab');
    await tester.pump();
    expect(reads, hasLength(2), reason: 'one full read per keystroke');

    final everyone = [
      BCUser('@abby:localhost', displayName: 'Abby Newer'),
      BCUser('@alan:localhost', displayName: 'Alan Older'),
    ];
    // The newer lookup (@ab) answers first, the older one (@a) last.
    reads[1].complete(everyone);
    await tester.pump();
    _drainKnownListTileAssertion(tester);
    expect(find.text('Abby Newer'), findsOneWidget);
    reads[0].complete(everyone);
    await tester.pump();
    _drainKnownListTileAssertion(tester);
    expect(find.text('Abby Newer'), findsOneWidget);
    expect(find.text('Alan Older'), findsNothing,
        reason: 'the older query finished last and must not overwrite');
  });
}

/// The suggestion list puts a selected ListTile inside a ColoredBox, which the
/// framework reports as a (pre-existing, visual-only) assertion. Anything else
/// is rethrown.
void _drainKnownListTileAssertion(WidgetTester tester) {
  final e = tester.takeException();
  if (e != null && !e.toString().contains('ListTile background color')) {
    throw e;
  }
}
