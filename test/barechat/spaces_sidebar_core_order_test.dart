// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The root entries of the spaces sidebar come in the core's order (display
// name, case-insensitive; a placeholder "Empty Room" name is replaced by the
// alias), whatever order the spaces were inserted in; a nested space is no root.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/spaces_sidebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

BCRoom _space(
  String id,
  String? name, {
  List<String> children = const [],
  String? alias,
  int members = 0,
}) => BCRoom(
  id,
  name: name,
  isSpace: true,
  spaceChildren: children,
  canonicalAlias: alias,
  memberCount: members,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  testWidgets('root spaces are listed in the core order', (t) async {
    final rooms = [
      _space('!z:s', 'zeta', children: ['!n:s']),
      _space('!n:s', 'Aardvark nested'),
      _space('!b:s', 'Beta'),
      _space('!e:s', 'Empty Room', alias: '#gamma:s', members: 6),
      _space('!a:s', 'alpha'),
    ];
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (c, s) => Scaffold(body: BCSpacesSidebar(rooms: rooms)),
        ),
      ],
    );
    await t.pumpWidget(MaterialApp.router(routerConfig: router));
    await t.pump();
    final names = ['#gamma:s', 'alpha', 'Beta', 'zeta'];
    final ys = [for (final n in names) t.getTopLeft(find.text(n)).dy];
    expect(ys, orderedEquals([...ys]..sort()), reason: 'top to bottom: $names');
    expect(find.text('Aardvark nested'), findsNothing);
    expect(find.text('Empty Room'), findsNothing);
  });
}
