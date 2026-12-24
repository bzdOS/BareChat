// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:mocktail/mocktail.dart';

class MockMatrixBackend extends Mock implements MatrixBackend {
  bool _isLoggedIn = false;
  String _userId = '@testuser:localhost';
  String? _homeserver;

  @override
  bool get isLoggedIn => _isLoggedIn;

  @override
  String? get userId => _userId;

  String? get homeserver => _homeserver;

  void fakeLogin(String user, String hs) {
    _isLoggedIn = true;
    _userId = '@$user:${Uri.parse(hs).host}';
    _homeserver = hs;
  }

  void fakeLogout() {
    _isLoggedIn = false;
  }

  @override
  Future<void> init({String? dbPath, required StoreKey storeKey}) async {
    _isLoggedIn = false;
    _userId = '@testuser:localhost';
    _homeserver = null;
  }

  @override
  Future<BCStoreState> storeState(String dbPath) async {
    return BCStoreState(exists: false, encrypted: false, needsMigration: false);
  }
}
