// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: test/barechat/toggles_do_not_wait_test
// purpose: Every switch and picker of the settings screens shows the new value
//   in the first frame while the disk and the server take 3 seconds, and puts
//   the old one back, saying so, when the write is refused. A screen that grows
//   a control without being swept here fails the last test.
// END_AI_HEADER
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/app_settings_page.dart';
import 'package:barechat/barechat/ui/media_settings.dart';
import 'package:barechat/barechat/ui/notification_settings_page.dart';
import 'package:barechat/barechat/ui/platform_settings_page.dart';
import 'package:barechat/barechat/ui/room_settings.dart';
import 'package:barechat/barechat/ui/theme_settings.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/widgets/theme_builder.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// The store under SharedPreferences, to make its writes slow or refused.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:barechat/barechat/ui/widgets/settings_shell.dart';

const _roomId = '!room:example.org';
const _slow = Duration(seconds: 3);

/// The pages swept below.
const _swept = {
  'lib/barechat/ui/app_settings_page.dart',
  'lib/barechat/ui/media_settings.dart',
  'lib/barechat/ui/notification_settings_page.dart',
  'lib/barechat/ui/platform_settings_page.dart',
  'lib/barechat/ui/room_settings.dart',
  'lib/barechat/ui/theme_settings.dart',
  'lib/barechat/ui/user_settings.dart',
  // the language picker of the user settings page
  'lib/barechat/ui/widgets/language_picker.dart',
};

/// Files whose controls are not swept, with how many they hold: a new one
/// changes the number and has to be swept or explained here.
const _elsewhere = <String, int>{
  // Memory only: a dialog field, an attachment flag, a form step.
  'lib/barechat/ui/login.dart': 1,
  'lib/barechat/ui/widgets/chat_input.dart': 1,
  'lib/barechat/ui/widgets/dialogs.dart': 1,
  // AppState puts a refused choice back; the menu closes on the tap.
  'lib/barechat/ui/chat_list.dart': 1,
  // Agent pickers set the value before they write.
  'lib/barechat/agent/ui/agent_settings_page.dart': 2,
  'lib/barechat/agent/ui/model_picker.dart': 2,
};

/// A disk that takes [_slow] per write and can refuse.
class _Disk extends InMemorySharedPreferencesStore {
  _Disk() : super.empty();
  bool slow = false;
  bool refuse = false;

  Future<bool> _write(Future<bool> Function() write) async {
    if (slow) await Future<void>.delayed(_slow);
    return refuse ? false : write();
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) =>
      _write(() => super.setValue(valueType, key, value));

  @override
  Future<bool> remove(String key) => _write(() => super.remove(key));
}

class _Backend implements MatrixBackend {
  _Backend(this.disk);
  final _Disk disk;

  Future<void> _server() async {
    if (disk.slow) await Future<void>.delayed(_slow);
    if (disk.refuse) throw StateError('refused');
  }

  @override
  String? get userId => '@a:example.org';
  List<BCRoom> get rooms => [_room];
  @override
  Future<BCRoom?> getRoom(String roomId) async => _room;
  @override
  Future<List<BCUser>> getMembers(String roomId) async => [];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  Future<void> setIsDirect(String roomId, int isDirect) => _server();
  @override
  Future<void> setRoomNotificationMode(String roomId, String mode) => _server();
  @override
  Future<void> unmuteRoom(String roomId, bool encrypted, bool direct) =>
      _server();
  @override
  Future<int> mediaCacheSize() async => 0;
  @override
  Future<int> mediaArchiveSize() async => 0;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.isGetter) return null;
    return Future<dynamic>.value(null);
  }
}

final _room = BCRoom(_roomId, name: 'Room', membership: BCMembership.join);

final _pages = <String, Widget Function()>{
  'app': () => const BCAppSettings(),
  'media': () => const BCMediaSettings(),
  'notifications': () => const BCNotificationSettings(),
  'platform': () => const BCPlatformSettings(),
  'room': () => const BCRoomSettings(roomId: _roomId),
  'theme': () => ThemeBuilder(builder: (_, _, _) => const BCThemeSettings()),
  'user': () => const BCUserSettings(),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final disk = _Disk();
  setUpAll(() {
    SharedPreferencesStorePlatform.instance = disk;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('gal'), (_) async => true);
  });
  setUp(() {
    disk
      ..slow = false
      ..refuse = false;
  });
  tearDown(BareChatBackend.resetBackend);

  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> open(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(900, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    BareChatBackend.injectTestBackend(_Backend(disk));
    BareChatBackend().syncStoreForTest.merge([_room]);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: page,
      ),
    );
    await frames(tester);
  }

  // The app lock row opens its setup page instead of moving.
  bool moves(SwitchListTile s) =>
      s.onChanged != null &&
      !(s.secondary is BCSettingsPlate &&
          switch ((s.secondary! as BCSettingsPlate).icon) {
            BCIcon(:final glyph) => glyph == BCIcons.lock,
            _ => false,
          });

  Future<void> letTheWriteEnd(WidgetTester tester) async {
    await tester.pump(_slow * 2);
    await frames(tester);
  }

  for (final entry in _pages.entries) {
    for (final refuse in [false, true]) {
      final what = refuse ? 'returns on a refused write' : 'moves at the tap';
      testWidgets('${entry.key}: every switch and picker $what', (tester) async {
        await open(tester, entry.value());
        Future<void> said() async {
          if (refuse) expect(find.byType(SnackBar), findsOneWidget);
          await tester.pump(const Duration(seconds: 10));
          await frames(tester);
        }

        final switches = find.byType(SwitchListTile);
        expect(
          tester.widgetList(switches).length +
              tester.widgetList(find.byType(DropdownButton<String>)).length,
          isPositive,
          reason: 'nothing was swept on this page',
        );
        for (var i = 0; i < tester.widgetList(switches).length; i++) {
          SwitchListTile at() =>
              tester.widget<SwitchListTile>(switches.at(i));
          if (!moves(at())) continue;
          final before = at().value;
          disk
            ..slow = true
            ..refuse = refuse;
          await tester.tap(switches.at(i));
          await tester.pump();
          expect(at().value, !before, reason: 'switch $i waits for the write');
          await letTheWriteEnd(tester);
          expect(at().value, refuse ? before : !before, reason: 'switch $i');
          await said();
          disk
            ..slow = false
            ..refuse = false;
        }

        final pickers = find.byType(DropdownButton<String>);
        for (var i = 0; i < tester.widgetList(pickers).length; i++) {
          DropdownButton<String> at() =>
              tester.widget<DropdownButton<String>>(pickers.at(i));
          final before = at().value;
          await tester.tap(pickers.at(i));
          await tester.pumpAndSettle();
          disk
            ..slow = true
            ..refuse = refuse;
          final other = at().items!.lastWhere((e) => e.value != before).value;
          final item = find
              .byWidgetPredicate(
                (w) => w is DropdownMenuItem<String> && w.value == other,
              )
              .last;
          await tester.ensureVisible(item);
          await tester.tap(item, warnIfMissed: false);
          await tester.pump();
          expect(at().value, isNot(before), reason: 'picker $i waits');
          await letTheWriteEnd(tester);
          expect(
            at().value,
            refuse ? before : isNot(before),
            reason: 'picker $i',
          );
          await said();
          disk
            ..slow = false
            ..refuse = false;
        }
      });
    }
  }

  test('no switch or picker lives outside the sweep', () {
    final control = RegExp(
      r'\b(SwitchListTile|CheckboxListTile|RadioListTile|Switch|Checkbox|'
      r'SegmentedButton|DropdownButton|DropdownMenu)(\.adaptive)?'
      r'(<[\w?]+>)?\(',
    );
    final found = <String, int>{};
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      if (file.path.endsWith('.g.dart') || file.path.startsWith('lib/l10n/')) {
        continue;
      }
      final code = file
          .readAsLinesSync()
          .where((l) => !l.trimLeft().startsWith('//'))
          .join('\n');
      final n = control.allMatches(code).length;
      if (n > 0 && !_swept.contains(file.path)) found[file.path] = n;
    }
    expect(found, _elsewhere);
  });
}
