// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// purpose: two signed-in accounts over a scripted live core, for the tests and the schema scenario that switch
//   between them through the app's own account sheet.
// END_AI_HEADER

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/startup_progress.dart';
import 'package:barechat/barechat/domain/sync_core_state.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

const switchAlice = '@alice:example.org';
const switchBob = '@bob:example.org';

/// A live core of two accounts that counts what a switch asks of it.
class SwitchCore implements RustSdkBackend {
  SwitchCore(this._bobRooms);

  final List<BCRoom> Function() _bobRooms;
  String user = switchAlice;
  String bobDbPath = '';
  int getRoomsCalls = 0;
  int stateCalls = 0;

  /// The next answers of [chatListStateNow] that are "busy".
  int busyAnswers = 0;
  Duration previewDelay = Duration.zero;
  BCSyncResult? nextPoll;
  void Function()? wake;

  List<BCRoom> get _account => user == switchBob
      ? _bobRooms()
      : [BCRoom('!a:x', name: 'Alice room', latestEventTime: 1)];

  @override
  bool get isAvailable => true;
  @override
  bool get isLoggedIn => true;
  @override
  String? get userId => user;
  @override
  Future<void> init({String? dbPath, required StoreKey storeKey}) async {
    user = dbPath == bobDbPath ? switchBob : switchAlice;
  }

  @override
  void dispose() {}
  @override
  bool get sessionEnded => false;
  @override
  Future<BCStoreState> storeState(String dbPath) async => const BCStoreState(
    exists: false,
    encrypted: false,
    needsMigration: false,
  );
  @override
  Future<BCStartupProgress> readStartupProgress() async =>
      BCStartupProgress.none;
  @override
  String randomBytesBase64(int length) => 'a2V5';
  @override
  Future<List<BCRoom>> getRooms() async {
    getRoomsCalls++;
    return _account;
  }

  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    final r = nextPoll;
    nextPoll = null;
    return r;
  }

  @override
  void setSyncWakeListener(void Function()? onWake) => wake = onWake;
  @override
  Future<BCSyncState> readSyncState() async => const BCSyncState();

  @override
  Future<BCMessagesResult?> getCachedMessages(
    String roomId, {
    int limit = 30,
  }) async {
    if (previewDelay > Duration.zero) await Future<void>.delayed(previewDelay);
    return BCMessagesResult(
      [
        BCEvent(
          '\$$roomId',
          senderId: switchBob,
          senderName: 'Bob',
          body: 'hello',
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: 1 << 40,
        ),
      ],
      end: '',
      start: '',
    );
  }

  @override
  Future<void> chatListLatestEvent(String roomId, String eventJson) async {}

  @override
  Map<String, dynamic> chatListStateNow(String configJson) {
    stateCalls++;
    if (busyAnswers > 0) {
      busyAnswers--;
      throw const CoreError('chat_list_state failed: busy');
    }
    final rooms = _account;
    return {
      'ok': true,
      'rev': stateCalls,
      'state': {
        'sections': {
          'active': [
            for (final r in rooms.where((r) => !r.isSpace).take(5))
              {'id': r.id},
          ],
        },
        'top_level_spaces': [
          for (final r in rooms.where((r) => r.isSpace)) r.id,
        ],
      },
    };
  }

  @override
  Future<Map<String, dynamic>> chatListBanner(String rowsJson) async => {
    'ok': true,
  };

  // Nothing is being sent through the scripted core.
  @override
  Future<int> holdUnqueuedMedia(Duration wait) async => 0;
  @override
  bool holdMedia(
    String roomId,
    List<int> data,
    String mimeType,
    String filename,
    String caption,
  ) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// START_SET_UP_SWITCH
// purpose: the process state a switch test starts from: empty stores, test mode, the scripted core injected.
// input: core — the scripted core. sideEffects: resets singletons; undo with tearDownSwitch.
// END_SET_UP_SWITCH
Future<void> setUpSwitch(SwitchCore core) async {
  PackageInfo.setMockInitialValues(
    appName: 'BareChat',
    packageName: 'chat.barechat.barechat',
    version: 'test-version',
    buildNumber: '1',
    buildSignature: '',
  );
  SharedPreferences.setMockInitialValues({
    'whats_new_seen_version': 'test-version',
  });
  FlutterSecureStorage.setMockInitialValues(<String, String>{});
  await cfg.AppSettings.init(loadWebConfigFile: false);
  AccountManager.resetForTest();
  AccountManager.backgroundSessionStarter =
      ({
        required String userId,
        required String homeserver,
        required String dbPath,
      }) async => null;
  BareChatBackend.enableTestMode();
  BareChatBackend.injectTestBackend(core);
}

void tearDownSwitch() {
  BareChatBackend.resetBackend();
  BareChatBackend.disableTestMode();
  AccountManager().disposeBackgroundSessionsForTest();
  AccountManager.resetForTest();
}

/// Two accounts, Bob first in the list, Alice active. Real async (file store).
Future<void> addSwitchAccounts(SwitchCore core) async {
  final am = AccountManager();
  await am.load();
  await am.addAccount(userId: switchBob, homeserver: 'https://example.org');
  await am.addAccount(userId: switchAlice, homeserver: 'https://example.org');
  core.bobDbPath = am.accounts.first.dbPath;
}
