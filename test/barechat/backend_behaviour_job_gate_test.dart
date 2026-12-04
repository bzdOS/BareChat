// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// purpose: Behaviour of the fixed-name job slots of the generated backend. The
// native core keeps ONE result slot per job name (`search_users`, `upload`, ...)
// and Dart polls by that name, so two calls with the same name in flight at once
// would replace each other's slot and each be handed the other's answer. The
// backend is built with RustSdkBackend.withLookup and a fake core that models the
// slot exactly like that (a start replaces the slot, a poll reads whatever the
// slot holds); every public method that owns a name is called twice at once and
// the core's own event log must show the second start only after the first call
// has read its answer. Falsified by removing a method's gate in the generated
// backend (the log then shows both starts before any answer).
import 'dart:ffi';

import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The fake core: one slot per job name, a log of what the core saw.
class _FakeCore {
  final log = <String>[];
  final _slots = <String, ({int id, int ticks})>{};
  var _starts = 0;

  int start(String name) {
    _starts++;
    log.add('start$_starts');
    _slots[name] = (id: _starts, ticks: 1);
    return 0;
  }

  /// '{}' is the core's "still pending" answer; the first poll after a start is
  /// always pending so two overlapping calls really overlap.
  String poll(String name) {
    final slot = _slots[name];
    if (slot == null) return '{}';
    if (slot.ticks > 0) {
      _slots[name] = (id: slot.id, ticks: slot.ticks - 1);
      return '{}';
    }
    log.add('answer${slot.id}');
    // One payload carrying every field any of the gated calls reads.
    return '{"n":${slot.id},"results":[],"room_id":"!r:s","content_uri":"mxc://s/u",'
        '"items":[],"viewers":[],"events":[],"end":"","start":""}';
  }

  Map<String, Function> symbols() => {
    'barechat_free_string': (Pointer<Utf8> p) => malloc.free(p),
    'barechat_job_poll': (Pointer<Void> h, Pointer<Utf8> name) =>
        poll(name.toDartString()).toNativeUtf8(),
    'barechat_search_user_directory':
        (Pointer<Void> h, Pointer<Utf8> q, int limit) => start('search_users'),
    'barechat_create_room':
        (
          Pointer<Void> h,
          Pointer<Utf8> n,
          Pointer<Utf8> t,
          int dm,
          Pointer<Utf8> inv,
          int enc,
        ) => start('create_room'),
    'barechat_create_space':
        (
          Pointer<Void> h,
          Pointer<Utf8> n,
          Pointer<Utf8> t,
          Pointer<Utf8> inv,
        ) => start('create_space'),
    'barechat_upload_media':
        (
          Pointer<Void> h,
          Pointer<Uint8> d,
          int len,
          Pointer<Utf8> mime,
          Pointer<Utf8> name,
        ) => start('upload'),
    'barechat_upload_media_for_room':
        (
          Pointer<Void> h,
          Pointer<Utf8> r,
          Pointer<Uint8> d,
          int len,
          Pointer<Utf8> mime,
          Pointer<Utf8> name,
        ) => start('upload'),
    'barechat_prepare_sticker_media':
        (Pointer<Void> h, Pointer<Utf8> r, Pointer<Utf8> u) =>
            start('prepare_sticker'),
    'barechat_get_story_items': (Pointer<Void> h, Pointer<Utf8> r) =>
        start('get_story_items'),
    'barechat_list_story_viewers': (Pointer<Void> h) =>
        start('list_story_viewers'),
    'barechat_invite_story_viewer': (Pointer<Void> h, Pointer<Utf8> u) =>
        start('invite_story_viewer'),
    'barechat_remove_story_viewer': (Pointer<Void> h, Pointer<Utf8> u) =>
        start('remove_story_viewer'),
  };
}

const _serial = ['start1', 'answer1', 'start2', 'answer2'];

void main() {
  late _FakeCore core;
  late RustSdkBackend backend;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    core = _FakeCore();
    final fns = core.symbols();
    backend = RustSdkBackend.withLookup((s) => fns[s]);
  });

  /// Each gated public method, as a call that can be issued twice at once.
  final calls = <String, Future<Object?> Function(RustSdkBackend b)>{
    'searchUserDirectory (job "search_users")': (b) =>
        b.searchUserDirectory('al'),
    'createRoom (job "create_room")': (b) => b.createRoom(name: 'r'),
    'createSpace (job "create_space")': (b) => b.createSpace(name: 's'),
    'uploadMedia (job "upload")': (b) => b.uploadMedia([1, 2], 'image/png'),
    'uploadMediaForRoom (job "upload")': (b) =>
        b.uploadMediaForRoom('!r:s', [1, 2], 'image/png'),
    'prepareStickerMedia (job "prepare_sticker")': (b) =>
        b.prepareStickerMedia('!r:s', 'mxc://s/x'),
    'getStoryItems (job "get_story_items")': (b) => b.getStoryItems('!r:s'),
    'listStoryViewers (job "list_story_viewers")': (b) => b.listStoryViewers(),
    'inviteStoryViewer (job "invite_story_viewer")': (b) =>
        b.inviteStoryViewer('@a:s'),
    'removeStoryViewer (job "remove_story_viewer")': (b) =>
        b.removeStoryViewer('@a:s'),
  };

  calls.forEach((name, call) {
    test('$name: a second overlapping call starts only after the first has '
        'read its own answer', () async {
      final a = call(backend);
      final b = call(backend);
      await Future.wait([a, b]);
      expect(core.log, _serial);
    });
  });

  test(
    'uploadMedia and uploadMediaForRoom share the one "upload" slot',
    () async {
      final a = backend.uploadMedia([1], 'image/png');
      final b = backend.uploadMediaForRoom('!r:s', [2], 'image/png');
      await Future.wait([a, b]);
      expect(core.log, _serial);
    },
  );
}
