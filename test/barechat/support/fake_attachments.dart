// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

/// A backend that only fetches attachments: each one asked for becomes a file
/// in a temporary directory of its own, as the core's download does.
class FakeAttachments implements MatrixBackend {
  FakeAttachments({this.history = const []}) {
    final root = Directory.systemTemp.createTempSync('attachments_');
    _root = root.path;
    BareChatBackend.injectTestBackend(this);
    addTearDown(() {
      BareChatBackend.resetBackend();
      root.deleteSync(recursive: true);
    });
  }

  /// What one page of any room's history holds.
  final List<BCEvent> history;

  /// The mxc addresses asked for.
  final List<String> asked = [];

  late final String _root;

  @override
  String? get userId => null;

  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async {
    final media = jsonDecode(fileJson) as Map;
    asked.add(media['url'] as String);
    final ext = media['ext'];
    // named as the core names it
    final name = ext == null ? '${asked.length}' : '${asked.length}.$ext';
    final file = File('$_root/$name')..writeAsStringSync('media');
    return file.path;
  }

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(history);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
