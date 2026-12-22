// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_HUB_VIEW_TWO_VERSIONS_TEST
/// purpose: The update path of the hub view in one run of one binary: the plugin
///   room serves the real server package (v1), then a second version (v2); the
///   canonical dumps of the open screen differ and both pointers pass sha256 and
///   the semver check.
/// intent: equal dumps are a failure: a page that does not follow the room
///   cannot pass.
/// fixture: fixtures/hub_view_package.json + pointer.json are the server's
///   bytes; hub_view_package_v2.json + pointer_v2.json are a mutated copy. The
///   dumps are compared with fixtures/hub_view_screen_v*.canonical.json
///   (UPDATE_CONFORMANCE=1 rewrites them after a reviewed change).
// END_HUB_VIEW_TWO_VERSIONS_TEST
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/render/hub_view.dart';
import 'package:barechat/render/preconditions.dart';
import 'package:barechat/render/renderer.dart';
import 'package:barechat/render/semver_rule.dart';
import 'package:barechat/render/version_pointer.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../mocks/mock_matrix_backend.dart';
import '../../mocks/settle_io.dart';

const String _fixtures = 'test/widgets/hub/fixtures';

/// One version as the room serves it: the pointer file plus the media URI the
/// publisher adds, and the package bytes behind it.
class _Version {
  _Version(String pointerFile, String packageFile, this.mxc)
    : bytes = File('$_fixtures/$packageFile').readAsBytesSync(),
      pointerJson = <String, Object?>{
        ...jsonDecode(File('$_fixtures/$pointerFile').readAsStringSync())
            as Map<String, dynamic>,
        'mxc_uris': <String>[mxc],
      };

  final String mxc;
  final List<int> bytes;
  final Map<String, Object?> pointerJson;

  VersionPointer get pointer => VersionPointer.fromJson(pointerJson);
}

/// What the open page draws, in tree order: every hub widget with the arguments
/// it got.
// START_HUB_SCREEN_DUMP
String _dump(WidgetTester t) {
  final drawn = find.descendant(
    of: find.bySemanticsIdentifier(FleetHubIds.hubBoard),
    matching: find.byWidgetPredicate(
      (w) =>
          w is HubTaskCard ||
          w is HubPresenceStrip ||
          w is HubLawsCard ||
          w is HubJournalRow,
    ),
  );
  return const JsonEncoder.withIndent('  ').convert(<Object?>[
    for (final w in t.widgetList(drawn))
      switch (w) {
        HubTaskCard() => <String, Object?>{
          'type': 'TaskCard',
          'id': w.id,
          'title': w.title,
          'priority': w.priority,
        },
        HubPresenceStrip() => <String, Object?>{
          'type': 'PresenceStrip',
          'people': w.people,
        },
        HubLawsCard() => <String, Object?>{'type': 'LawsCard', 'laws': w.laws},
        HubJournalRow() => <String, Object?>{
          'type': 'JournalRow',
          'kind': w.kind,
          'text': w.text,
        },
        _ => throw StateError('not a dumped widget: $w'),
      },
  ]);
}
// END_HUB_SCREEN_DUMP

void _expectReference(String name, String actual) {
  final file = File('$_fixtures/$name');
  if (Platform.environment['UPDATE_CONFORMANCE'] == '1') {
    file.writeAsStringSync('$actual\n');
    return;
  }
  expect(actual, file.readAsStringSync().trim());
}

void main() {
  testWidgets('two package versions in one run give two screen dumps', (
    t,
  ) async {
    final v1 = _Version(
      'pointer.json',
      'hub_view_package.json',
      'mxc://hubd/v1',
    );
    final v2 = _Version(
      'pointer_v2.json',
      'hub_view_package_v2.json',
      'mxc://hubd/v2',
    );
    for (final v in [v1, v2]) {
      expect(packageSha256(v.bytes), v.pointer.sha256);
      expect(
        widgetSetSupported(
          required: v.pointer.widgetSetVersion,
          client: kClientWidgetSetVersion,
        ),
        isTrue,
      );
    }

    var served = v1;
    final mock = MockMatrixBackend()..fakeLogin('owner', 'https://hs.test');
    when(
      () => mock.getStateEvent(kHubPluginRoomId, kHubViewEventType),
    ).thenAnswer((_) async => jsonEncode(served.pointerJson));
    when(() => mock.downloadMedia(any())).thenAnswer((call) async {
      final request = call.positionalArguments.single as Map<String, dynamic>;
      final media = {v1.mxc: v1.bytes, v2.mxc: v2.bytes};
      File(request['dest'] as String).writeAsBytesSync(media[request['mxc']]!);
      return <String, dynamic>{'path': request['dest']};
    });
    BareChatBackend.injectTestBackend(mock);
    addTearDown(BareChatBackend.resetBackend);
    BareChatBackend().syncStoreForTest.addMissing([
      BCRoom(kHubPluginRoomId, membership: BCMembership.join),
    ]);

    await t.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(body: HubPluginView(local: SizedBox())),
      ),
    );
    await t.settleIo();
    final first = _dump(t);

    served = v2;
    // What a sync tick does: the backend notifies its listeners.
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    BareChatBackend().notifyListeners();
    await t.settleIo();
    final second = _dump(t);

    expect(second, isNot(first), reason: 'the screen did not follow the room');
    _expectReference('hub_view_screen_v1.canonical.json', first);
    _expectReference('hub_view_screen_v2.canonical.json', second);
    expect(t.takeException(), isNull);
  });
}
