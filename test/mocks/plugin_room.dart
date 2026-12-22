// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: test/mocks/plugin_room
// purpose: A signed-in backend double with the hub plugin room: its one state
//   event and media, filled by the test with a view package.
// END_AI_HEADER
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/render/hub_view.dart';
import 'package:barechat/render/preconditions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'mock_matrix_backend.dart';

/// The plugin room as the client sees it: one state event and the media.
class PluginRoom {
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

PluginRoom setUpPluginRoom({bool joined = true}) {
  final room = PluginRoom();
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
