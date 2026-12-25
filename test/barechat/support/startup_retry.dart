// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The pieces of "start-up failed, Retry" shared by the two tests of it. Each
// case is a file of its own: the app's sync is assigned once per process, and
// only a process that never started shows the failure.
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/startup.dart';
import 'package:barechat/barechat/startup_error_app.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../mocks/mock_matrix_backend.dart';

/// The key a new store gets.
final newKey = base64.encode(List.filled(32, 7));

/// Secure storage whose reads answer as [onRead] says.
class Storage extends FlutterSecureStorage {
  Storage(this.onRead, [this.values = const {}]);
  final Future<void> Function() onRead;
  Map<String, String> values;
  final written = <String>[];

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    await onRead();
    return values[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    written.add(key);
    values = {...values, key: value!};
  }
}

class Client extends MockMatrixBackend {
  Client({this.existing = false});

  /// An encrypted store with a session in it is on disk.
  final bool existing;
  String? openedWith;

  @override
  bool get isLoggedIn => openedWith != null && existing;
  @override
  Future<void> init({String? dbPath, required StoreKey storeKey}) async =>
      openedWith = storeKey.value;
  @override
  Future<BCStoreState> storeState(String dbPath) async => BCStoreState(
    exists: existing,
    encrypted: existing,
    needsMigration: false,
  );
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => null;
  @override
  Future<List<BCRoom>> getRooms() async => [];
}

/// Start the app against [storage] as main() does, and keep what Retry runs.
class Launch {
  Launch(this.db, Storage storage, {this.existing = false}) {
    BareChatBackend.newBackend = () {
      final client = Client(existing: existing);
      clients.add(client);
      return client;
    };
    BareChatBackend().storeKeys = StoreKeyService(
      storage: storage,
      randomB64: (_) => newKey,
    );
  }

  final String db;
  final bool existing;
  final clients = <Client>[];
  Future<StartupErrorApp?>? _again;

  Future<StartupErrorApp?> start() async =>
      await runStartupSteps([
            () => startupStep(() async => AppState().init(dbPath: db)),
          ], () => _again = start())
          as StartupErrorApp?;

  /// The button of [screen].
  Future<StartupErrorApp?> retry(StartupErrorApp screen) {
    screen.onRetry();
    return _again!;
  }
}
