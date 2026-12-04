// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-ROOM-045
// REQ-ROOM-046
// purpose: Behaviour of the per-call job slots of the generated backend. The
// native core keeps ONE result slot per job name and Dart polls by that name, so
// two calls of one operation that share a name would replace each other's slot
// and each be handed the other's answer. Every operation that used a fixed name
// (search, create room/space, upload, sticker, stories, account flows, backup
// recovery) now passes the core its own slot name per call. The backend is built
// with RustSdkBackend.withLookup and a fake core that models the slot exactly
// like the real one (a start under a name replaces that name's slot, a poll
// reads whatever the slot holds). Each public method is called twice at once:
// both starts must be seen before any answer, and each call must read its own
// answer. Falsified by going back to one fixed name for an operation (the
// second start then replaces the first and both calls read answer 2).
import 'dart:ffi';

import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The fake core: one slot per job name, a log of what the core saw.
class _FakeCore {
  final log = <String>[];
  final _slots = <String, ({int id, int ticks, String tag})>{};
  var _starts = 0;

  /// [tag] is the call's own input (a room name, a server name): it is echoed
  /// back in the answer, so a test can see whose answer a call was handed.
  int start(Pointer<Utf8> op, [Pointer<Utf8>? tag]) {
    _starts++;
    log.add('start$_starts');
    _slots[op.toDartString()] = (
      id: _starts,
      ticks: 1,
      tag: tag == null || tag == nullptr ? '' : tag.toDartString(),
    );
    return 0;
  }

  /// '{}' is the core's "still pending" answer; the first poll after a start is
  /// always pending so two overlapping calls really overlap.
  String poll(String name) {
    final slot = _slots[name];
    if (slot == null) return '{}';
    if (slot.ticks > 0) {
      _slots[name] = (id: slot.id, ticks: slot.ticks - 1, tag: slot.tag);
      return '{}';
    }
    log.add('answer${slot.id}');
    // One payload carrying every field any of the calls reads; the answer id is
    // in the fields the tests compare.
    final n = slot.id;
    final tag = slot.tag;
    return '{"n":$n,"homeserver":"hs-$tag","room_id":"!$tag:s","content_uri":"mxc://s/u$n",'
        '"sid":"sid$n","client_secret":"cs$n","submit_url":"","event_id":"\$e$n",'
        '"results":[],"items":[],"viewers":[],"authors":[],"events":[],"end":"","start":""}';
  }

  Map<String, Function> symbols() => {
    'barechat_free_string': (Pointer<Utf8> p) => malloc.free(p),
    'barechat_job_poll': (Pointer<Void> h, Pointer<Utf8> name) =>
        poll(name.toDartString()).toNativeUtf8(),
    'barechat_search_user_directory':
        (Pointer<Void> h, Pointer<Utf8> q, int limit, Pointer<Utf8> op) =>
            start(op),
    'barechat_create_room':
        (
          Pointer<Void> h,
          Pointer<Utf8> n,
          Pointer<Utf8> t,
          int dm,
          Pointer<Utf8> inv,
          int enc,
          Pointer<Utf8> op,
        ) => start(op, n),
    'barechat_create_space':
        (
          Pointer<Void> h,
          Pointer<Utf8> n,
          Pointer<Utf8> t,
          Pointer<Utf8> inv,
          Pointer<Utf8> op,
        ) => start(op),
    'barechat_upload_media':
        (
          Pointer<Void> h,
          Pointer<Uint8> d,
          int len,
          Pointer<Utf8> mime,
          Pointer<Utf8> name,
          Pointer<Utf8> op,
        ) => start(op),
    'barechat_upload_media_for_room':
        (
          Pointer<Void> h,
          Pointer<Utf8> r,
          Pointer<Uint8> d,
          int len,
          Pointer<Utf8> mime,
          Pointer<Utf8> name,
          Pointer<Utf8> op,
        ) => start(op),
    'barechat_prepare_sticker_media':
        (Pointer<Void> h, Pointer<Utf8> r, Pointer<Utf8> u, Pointer<Utf8> op) =>
            start(op),
    'barechat_get_story_items':
        (Pointer<Void> h, Pointer<Utf8> r, Pointer<Utf8> op) => start(op),
    'barechat_list_story_viewers': (Pointer<Void> h, Pointer<Utf8> op) =>
        start(op),
    'barechat_invite_story_viewer':
        (Pointer<Void> h, Pointer<Utf8> u, Pointer<Utf8> op) => start(op),
    'barechat_remove_story_viewer':
        (Pointer<Void> h, Pointer<Utf8> u, Pointer<Utf8> op) => start(op),
    'barechat_story_feed': (Pointer<Void> h, Pointer<Utf8> op) => start(op),
    'barechat_ensure_story_room': (Pointer<Void> h, Pointer<Utf8> op) =>
        start(op),
    'barechat_discover_homeserver':
        (Pointer<Void> h, Pointer<Utf8> i, Pointer<Utf8> op) => start(op, i),
    'barechat_request_password_reset':
        (Pointer<Void> h, Pointer<Utf8> hs, Pointer<Utf8> e, Pointer<Utf8> op) =>
            start(op),
    'barechat_resend_password_reset':
        (
          Pointer<Void> h,
          Pointer<Utf8> hs,
          Pointer<Utf8> e,
          Pointer<Utf8> cs,
          int attempt,
          Pointer<Utf8> op,
        ) => start(op),
    'barechat_request_registration_token_email':
        (
          Pointer<Void> h,
          Pointer<Utf8> hs,
          Pointer<Utf8> e,
          int attempt,
          Pointer<Utf8> op,
        ) => start(op),
    'barechat_request_registration_token_msisdn':
        (
          Pointer<Void> h,
          Pointer<Utf8> hs,
          Pointer<Utf8> c,
          Pointer<Utf8> p,
          int attempt,
          Pointer<Utf8> op,
        ) => start(op),
    'barechat_recover_backup':
        (Pointer<Void> h, Pointer<Utf8> k, Pointer<Utf8> op) => start(op),
  };
}

void main() {
  late _FakeCore core;
  late RustSdkBackend backend;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    core = _FakeCore();
    final fns = core.symbols();
    backend = RustSdkBackend.withLookup((s) => fns[s]);
  });

  /// Each public method that used a fixed job name, as a call that can be
  /// issued twice at once.
  final calls = <String, Future<Object?> Function(RustSdkBackend b)>{
    'searchUserDirectory': (b) => b.searchUserDirectory('al'),
    'createRoom': (b) => b.createRoom(name: 'r'),
    'createSpace': (b) => b.createSpace(name: 's'),
    'uploadMedia': (b) => b.uploadMedia([1, 2], 'image/png'),
    'uploadMediaForRoom': (b) =>
        b.uploadMediaForRoom('!r:s', [1, 2], 'image/png'),
    'prepareStickerMedia': (b) => b.prepareStickerMedia('!r:s', 'mxc://s/x'),
    'getStoryItems': (b) => b.getStoryItems('!r:s'),
    'listStoryViewers': (b) => b.listStoryViewers(),
    'inviteStoryViewer': (b) => b.inviteStoryViewer('@a:s'),
    'removeStoryViewer': (b) => b.removeStoryViewer('@a:s'),
    'storyFeed': (b) => b.storyFeed(),
    'discoverHomeserver': (b) => b.discoverHomeserver('example.org'),
    'requestPasswordReset': (b) => b.requestPasswordReset('https://s', 'a@b.c'),
    'resendPasswordReset': (b) =>
        b.resendPasswordReset('https://s', 'a@b.c', 'secret', 2),
    'requestRegistrationTokenEmail': (b) =>
        b.requestRegistrationTokenEmail('https://s', 'a@b.c', 1),
    'requestRegistrationTokenMsisdn': (b) =>
        b.requestRegistrationTokenMsisdn('https://s', 'GB', '7700900000', 1),
  };

  calls.forEach((name, call) {
    test('$name: two overlapping calls both start before either answer is '
        'read', () async {
      final a = call(backend);
      final b = call(backend);
      await Future.wait([a, b]);
      expect(core.log.take(2), ['start1', 'start2']);
      expect(core.log.skip(2).toSet(), {'answer1', 'answer2'});
    });
  });

  test('discoverHomeserver: each of two overlapping calls reads its own '
      'answer', () async {
    final a = backend.discoverHomeserver('first.example');
    final b = backend.discoverHomeserver('second.example');
    expect(await Future.wait([a, b]), ['hs-first.example', 'hs-second.example']);
  });

  test('createRoom: each of two overlapping calls reads its own answer',
      () async {
    final a = backend.createRoom(name: 'first');
    final b = backend.createRoom(name: 'second');
    expect(await Future.wait([a, b]), ['!first:s', '!second:s']);
  });

  test('uploadMedia and uploadMediaForRoom overlap without sharing a slot',
      () async {
    final a = backend.uploadMedia([1], 'image/png');
    final b = backend.uploadMediaForRoom('!r:s', [2], 'image/png');
    final got = await Future.wait<Object?>([a, b]);
    expect(got[0], 'mxc://s/u1');
    expect((got[1] as Map)['n'], 2);
  });

  // ensureStoryRoom and recoverBackup are NOT in the overlap table above: with a
  // slot per call they must not run twice at once.
  test('ensureStoryRoom: two overlapping calls start the core job once and '
      'share the room id', () async {
    final a = backend.ensureStoryRoom();
    final b = backend.ensureStoryRoom();
    final got = await Future.wait([a, b]);
    expect(core.log.where((e) => e.startsWith('start')).length, 1);
    expect(got[0], isNotNull);
    expect(got[1], got[0]);
    // The flight is over: a later call runs its own job.
    await backend.ensureStoryRoom();
    expect(core.log.where((e) => e.startsWith('start')).length, 2);
  });

  test('recoverBackup: two overlapping recoveries never run two core jobs at '
      'once', () async {
    final a = backend.recoverBackup('key one');
    final b = backend.recoverBackup('key two');
    await Future.wait([a, b]);
    expect(core.log, ['start1', 'answer1', 'start2', 'answer2']);
  });
}
