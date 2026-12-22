// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_HUB_VIEW_FROM_ROOM_TEST
/// purpose: The hub page draws the view the plugin room carries: one binary,
///   package v1 then v2 in the room changes the open widget tree; a bad sha256,
///   a broken package or no package keeps the local tabs under a line saying
///   the view has not arrived, never a crash or an empty screen.
/// intent: the test goes through HubOverviewPage, the page the app opens, so
///   dropping the wiring turns it red.
// END_HUB_VIEW_FROM_ROOM_TEST
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/agent/hub/hub_overview_page.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/render/hub_view.dart';
import 'package:barechat/render/preconditions.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../mocks/mock_matrix_backend.dart';
import '../mocks/settle_io.dart';

/// The plugin room as the client sees it: one state event and the media.
class _Room {
  String state = '{}';
  final media = <String, List<int>>{};
  int downloads = 0;

  /// The temporary directories the page handed to the core.
  final dirs = <Directory>[];

  /// Thrown instead of the next media answer, once.
  Error? failNext;

  /// Puts [package] into the media repo and points the room at it.
  void publish(
    Object package, {
    String? sha,
    String version = '1.0.1',
    String fallback = 'view not available',
  }) {
    final bytes = utf8.encode(
      package is String ? package : jsonEncode(package),
    );
    final mxc = 'mxc://hubd/view${media.length}';
    media[mxc] = bytes;
    state = jsonEncode({
      'widgetSetVersion': version,
      'sha256': sha ?? packageSha256(bytes),
      'mxc_uris': [mxc],
      'fallbackText': fallback,
    });
  }
}

Map<String, Object> _package(List<Map<String, Object?>> widgets) => {
  'widgets': widgets,
  'data': {'view': 'HubWhole'},
};

final _v1 = _package([
  {
    'type': 'TaskCard',
    'data': {'id': 't1', 'title': 'first view', 'priority': 'high'},
  },
  {'type': 'HubFallback'},
]);

final _v2 = _package([
  {
    'type': 'Column',
    'data': {
      'children': [
        {
          'type': 'LawsCard',
          'data': {
            'laws': ['second view'],
          },
        },
        {
          'type': 'JournalRow',
          'data': {'kind': 'done', 'text': 'from the room'},
        },
      ],
    },
  },
]);

_Room _setUp({bool joined = true}) {
  final room = _Room();
  final mock = MockMatrixBackend()..fakeLogin('owner', 'https://hs.test');
  when(
    () => mock.getStateEvent(kHubPluginRoomId, kHubViewEventType),
  ).thenAnswer((_) async => room.state);
  when(() => mock.downloadMedia(any())).thenAnswer((call) async {
    final request = call.positionalArguments.single as Map<String, dynamic>;
    room.downloads++;
    room.dirs.add(File(request['dest'] as String).parent);
    final failure = room.failNext;
    if (failure != null) {
      room.failNext = null;
      throw failure;
    }
    File(
      request['dest'] as String,
    ).writeAsBytesSync(room.media[request['mxc']]!);
    return <String, dynamic>{'path': request['dest']};
  });
  BareChatBackend.injectTestBackend(mock);
  addTearDown(BareChatBackend.resetBackend);
  BareChatBackend().syncStoreForTest.addMissing([
    BCRoom(
      kHubPluginRoomId,
      membership: joined ? BCMembership.join : BCMembership.invite,
    ),
  ]);
  return room;
}

Future<void> _open(WidgetTester t) async {
  await t.pumpWidget(
    const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: HubOverviewPage(tools: []),
    ),
  );
  await t.settleIo();
}

/// What a sync tick does: the backend notifies its listeners.
Future<void> _sync(WidgetTester t) async {
  // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
  BareChatBackend().notifyListeners();
  await t.settleIo();
}

Finder _onBoard(Finder matching) => find.descendant(
  of: find.bySemanticsIdentifier(FleetHubIds.hubBoard),
  matching: matching,
);

T _drawn<T extends Widget>(WidgetTester t) =>
    t.widget<T>(_onBoard(find.byType(T)));

/// No view: the pending line over the three local tabs, no board.
void _expectLocal() {
  expect(
    find.bySemanticsIdentifier(FleetHubIds.viewPending),
    findsOneWidget,
  );
  expect(find.bySemanticsIdentifier(FleetHubIds.hubBoard), findsNothing);
  expect(find.byType(Tab), findsNWidgets(3));
  expect(find.byType(TabBarView), findsOneWidget);
}

void main() {
  testWidgets('a new package in the room changes the open page', (t) async {
    final room = _setUp()..publish(_v1);
    await _open(t);
    expect(_drawn<HubTaskCard>(t).title, 'first view');

    await _sync(t);
    expect(room.downloads, 1, reason: 'the same pointer is not fetched again');

    room.publish(_v2);
    await _sync(t);
    expect(find.byType(HubTaskCard), findsNothing);
    expect(_drawn<HubLawsCard>(t).laws, ['second view']);
    expect(_drawn<HubJournalRow>(t).text, 'from the room');
    expect(t.takeException(), isNull);
  });

  testWidgets('bad sha256 keeps the local tabs, then recovers', (t) async {
    final room = _setUp()..publish(_v1, sha: 'deadbeef');
    await _open(t);
    _expectLocal();
    expect(find.byType(HubTaskCard), findsNothing);

    room.publish(_v1);
    await _sync(t);
    expect(_drawn<HubTaskCard>(t).title, 'first view');
  });

  testWidgets('a type error while reading does not freeze the page', (t) async {
    final room = _setUp()
      ..publish(_v1)
      ..failNext = TypeError();
    await _open(t);
    _expectLocal();
    expect(room.dirs.single.existsSync(), isFalse, reason: 'left on a throw');

    room.publish(_v2);
    await _sync(t);
    expect(_drawn<HubLawsCard>(t).laws, ['second view']);
    expect(t.takeException(), isNull);
  });

  testWidgets('no pointer: local tabs, a pointer switches the page', (t) async {
    final room = _setUp();
    await _open(t);
    _expectLocal();
    expect(room.downloads, 0);

    room.publish(_v1);
    await _sync(t);
    expect(_drawn<HubTaskCard>(t).title, 'first view');
    expect(find.bySemanticsIdentifier(FleetHubIds.viewPending), findsNothing);
    expect(find.byType(Tab), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('a room the account only is invited to gives no view', (t) async {
    final room = _setUp(joined: false)..publish(_v1);
    await _open(t);
    _expectLocal();
    expect(room.downloads, 0);
  });

  final broken = <String, void Function(_Room)>{
    'newer widget set': (r) => r.publish(_v1, version: '1.1.0'),
    'not JSON': (r) => r.publish('{'),
    'wrong shape': (r) => r.publish('{"widgets": 7}'),
    'nothing to draw': (r) => r.publish(
      _package([
        {'type': 'HubFallback'},
      ]),
    ),
    'no builder': (r) => r.publish(
      _package([
        {
          'type': 'HubColumn',
          'data': {
            'children': [
              {'type': 'NoSuchWidget'},
            ],
          },
        },
      ]),
    ),
    'null in widget data': (r) => r.publish(
      _package([
        {
          'type': 'TaskCard',
          'data': {'title': null},
        },
      ]),
    ),
    'too large': (r) => r.publish(' ' * (kMaxPackageSize + 1)),
  };
  for (final entry in broken.entries) {
    testWidgets('${entry.key}: the local tabs', (t) async {
      final room = _setUp();
      entry.value(room);
      await _open(t);
      _expectLocal();
      expect(t.takeException(), isNull);
    });
  }
}
