// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// ticket-81 live confirmation against the local synapse (127.0.0.1:8449).
//
// Headless FFI driver, same conventions as tool/dur_*.dart. Subcommands:
//   prepare <store>                online: fresh store, login, sync, pick room,
//                                  one get_messages (populates event cache)
//   send-hang <store> <marker>     online: restore session, call sendMessage
//                                  (blocks in FFI); the ORCHESTRATOR kill -9s
//                                  this process ~20ms into the call
//   verify <store> <marker>        online: restore, sync, get_messages, look
//                                  for the marker — ticket-81(1)
//   offline-send <store> <prefix>  run with dport 8449 DROPped: restore
//                                  session, queue 3 sends, exit — ticket-81(2)
//   flush-check <store> <prefix>   online: restore, loop sync<=60s, then
//                                  get_messages — count delivered markers
//   coldstart <store>              run under `unshare --net`: restore session,
//                                  get_messages first page offline — ticket-81(3)
import 'dart:convert';
import 'dart:io';
import 'dart:ffi';
import 'package:ffi/ffi.dart';

final String hs = 'http://127.0.0.1:8449';
final String user = 'bc_dev_alice_sandbox';
final String pw = 'pw-123456';

void main(List<String> args) async {
  final mode = args[0];
  final store = args[1];
  final marker = args.length > 2 ? args[2] : '';

  final lib = DynamicLibrary.open(
      'native/barechat_core/target/debug/libbarechat_core.so');
  final init = lib.lookupFunction<
      Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>),
      Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>)>('barechat_init');
  final destroy = lib.lookupFunction<Void Function(Pointer<Void>),
      void Function(Pointer<Void>)>('barechat_destroy');
  final login = lib.lookupFunction<
      Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>),
      int Function(
          Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>)>(
      'barechat_login');
  final authPoll = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>),
      Pointer<Utf8> Function(Pointer<Void>)>('barechat_auth_poll');
  final sync = lib.lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)>('barechat_sync');
  final sendMsg = lib.lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>),
      Pointer<Utf8> Function(
          Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)>(
      'barechat_send_message');
  final getRooms = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>),
      Pointer<Utf8> Function(Pointer<Void>)>('barechat_get_rooms');
  final getMessages = lib.lookupFunction<
      Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32),
      int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, int)>(
      'barechat_get_messages');
  final jobPoll = lib.lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)>(
      'barechat_job_poll');
  final isLoggedIn = lib.lookupFunction<Int32 Function(Pointer<Void>),
      int Function(Pointer<Void>)>('barechat_is_logged_in');
  final pendingSends = lib.lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)>(
      'barechat_get_pending_sends');
  final freeStr = lib.lookupFunction<Void Function(Pointer<Utf8>),
      void Function(Pointer<Utf8>)>('barechat_free_string');

  String ps(Pointer<Utf8> p) => p == nullptr ? 'null' : p.toDartString();
  void fp(Pointer<Utf8>? p) {
    if (p != nullptr) freeStr(p!);
  }

  final storeP = store.toNativeUtf8(allocator: malloc);
  final h = init(storeP, nullptr);

  Future<String> poll(String op,
      {int tries = 200, int delayMs = 100}) async {
    final opP = op.toNativeUtf8(allocator: malloc);
    try {
      for (var i = 0; i < tries; i++) {
        final r = jobPoll(h, opP);
        final s = ps(r);
        fp(r);
        if (s != '{}') return s;
        await Future.delayed(Duration(milliseconds: delayMs));
      }
      return '{"error":"timeout waiting for job $op"}';
    } finally {
      malloc.free(opP);
    }
  }

  Future<bool> doLogin() async {
    final hsP = hs.toNativeUtf8(allocator: malloc);
    final uP = user.toNativeUtf8(allocator: malloc);
    final pP = pw.toNativeUtf8(allocator: malloc);
    final rc = login(h, hsP, uP, pP);
    malloc.free(hsP);
    malloc.free(uP);
    malloc.free(pP);
    if (rc != 0) return false;
    for (var i = 0; i < 200; i++) {
      final pp = authPoll(h);
      final s = ps(pp);
      fp(pp);
      if (s.contains('error')) return false;
      if (s != '{}') return true;
      await Future.delayed(const Duration(milliseconds: 100));
    }
    return false;
  }

  Future<void> syncN(int n) async {
    for (var i = 0; i < n; i++) {
      final s = sync(h, nullptr);
      fp(s);
      await Future.delayed(const Duration(milliseconds: 400));
    }
  }

  List<String> findRooms() {
    final r = getRooms(h);
    final raw = ps(r);
    fp(r);
    return RegExp(r'!(?:[A-Za-z0-9:+._=-])+:(?:[A-Za-z0-9.-])+')
        .allMatches(raw)
        .map((m) => m.group(0)!)
        .toSet()
        .toList();
  }

  Future<List<dynamic>> fetchMessages(String room) async {
    final rP = room.toNativeUtf8(allocator: malloc);
    getMessages(h, rP, nullptr, 50);
    malloc.free(rP);
    final json = await poll('messages');
    final decoded = jsonDecode(json);
    if (decoded is Map<String, dynamic>) {
      return (decoded['events'] as List? ?? []);
    }
    return [];
  }

  switch (mode) {
    case 'prepare':
      {
        final dir = Directory(store);
        if (dir.existsSync()) dir.deleteSync(recursive: true);
        dir.createSync(recursive: true);
        if (!await doLogin()) {
          print('PREPARE_FAIL login');
          exit(1);
        }
        await syncN(8);
        final rooms = findRooms();
        if (rooms.isEmpty) {
          print('PREPARE_FAIL no-room');
          exit(1);
        }
        final room = rooms.first;
        final events = await fetchMessages(room);
        final logged = isLoggedIn(h);
        print('PREPARE_OK room=$room cached=${events.length} logged=$logged');
      }
    case 'send-hang':
      {
        if (!await doLogin()) {
          print('SEND_FAIL login');
          exit(1);
        }
        await syncN(8);
        final rooms = findRooms();
        if (rooms.isEmpty) {
          print('SEND_FAIL no-room');
          exit(1);
        }
        final room = rooms.first;
        // Orchestrator signal: device lists are fresh from sync now — safe
        // to blackhole the network; the next step is the queue write.
        stdout.writeln('SYNCED_NOW');
        await stdout.flush();
        // Blackhole the homeserver SYNCHRONOUSLY, inside this process, so
        // the kill below is guaranteed to land after the durable queue
        // write (which precedes the network attempt) and during it.
        await Process.run('iptables',
            ['-I', 'OUTPUT', '1', '-p', 'tcp', '--dport', '8449', '-j', 'DROP']);
        final content = jsonEncode({'msgtype': 'm.text', 'body': marker});
        final cP = content.toNativeUtf8(allocator: malloc);
        final rP = room.toNativeUtf8(allocator: malloc);
        stdout.writeln('SENDING_NOW');
        await stdout.flush();
        // Blocks in FFI while the HTTP request runs — the orchestrator
        // kill -9s us here.
        final res = sendMsg(h, rP, cP);
        final resStr = ps(res);
        fp(res);
        malloc.free(cP);
        malloc.free(rP);
        print('SEND_RETURNED result=$resStr');
      }
    case 'verify':
      {
        // The app on restart RESUMES its stored session — it never
        // re-logins (a re-login mints a new device and would orphan the
        // persisted send queue we are trying to verify).
        final restored = isLoggedIn(h) != 0;
        print('VERIFY_RESTORED restored=$restored');
        if (!restored) {
          print('VERIFY_FAIL restore');
          exit(1);
        }
        await syncN(10);
        final rooms = findRooms();
        if (rooms.isEmpty) {
          print('VERIFY_FAIL no-room');
          exit(1);
        }
        var found = false;
        var total = 0;
        for (final room in rooms) {
          final events = await fetchMessages(room);
          final bodies =
              events.map((e) => e['body']?.toString() ?? '').toList();
          total += bodies.length;
          if (bodies.contains(marker)) found = true;
        }
        print('VERIFY ${found ? "FOUND" : "MISSING"} total=$total');
      }
    case 'offline-send':
      {
        // Network to the homeserver is DROPped by the orchestrator. The
        // session must restore from the store (as the app does on cold
        // start) — a fresh login is impossible offline.
        var ok = isLoggedIn(h) != 0;
        if (!ok) ok = await doLogin();
        print('OFFLINE_LOGIN ok=$ok (session restore may succeed offline)');
        if (!ok) {
          print('OFFLINE_FAIL login');
          exit(1);
        }
        final roomsL = findRooms();
        if (roomsL.isEmpty) {
          print('OFFLINE_FAIL no-room');
          exit(1);
        }
        final room = roomsL.first;
        for (var i = 0; i < 3; i++) {
          final m = '${marker}_$i-${DateTime.now().millisecondsSinceEpoch}';
          final content = jsonEncode({'msgtype': 'm.text', 'body': m});
          final cP = content.toNativeUtf8(allocator: malloc);
          final rP = room.toNativeUtf8(allocator: malloc);
          final res = sendMsg(h, rP, cP);
          final resStr = ps(res);
          fp(res);
          malloc.free(cP);
          malloc.free(rP);
          print('OFFLINE_SEND[$i] $m ${resStr.substring(0, resStr.length.clamp(0, 60))}');
          await Future.delayed(const Duration(milliseconds: 200));
        }
        // Three offline syncs: must not crash, must not deliver.
        await syncN(3);
        destroy(h);
        print('OFFLINE_SENT');
      }
    case 'offline-cycle':
      {
        // ticket-81(2): the exact defect — messages queued while offline,
        // then connectivity RESTORES IN THE SAME PROCESS. Self-contained:
        // this process drops its own network (iptables), queues 3 sends,
        // removes the rule, then sync-loops until the persisted queue
        // re-enables (sync tick) and delivers.
        if (!await doLogin()) {
          print('CYCLE_FAIL login');
          exit(1);
        }
        await syncN(8);
        final rooms = findRooms();
        if (rooms.isEmpty) {
          print('CYCLE_FAIL no-room');
          exit(1);
        }
        final room = rooms.first;
        // REJECT-with-reset, not silent DROP: a real network loss resets
        // in-flight connections, reqwest fails fast, discards the pooled
        // connection, and the queued item stays retryable — a silent DROP
        // would wedge the pooled connection (writes buffer forever) and the
        // next sync would hang instead of failing.
        await Process.run('iptables', [
          '-I', 'OUTPUT', '1', '-p', 'tcp', '--dport', '8449',
          '-j', 'REJECT', '--reject-with', 'tcp-reset'
        ]);
        print('CYCLE_OFFLINE');
        var queued = 0;
        for (var i = 0; i < 3; i++) {
          final m = '${marker}_$i-${DateTime.now().millisecondsSinceEpoch}';
          final content = jsonEncode({'msgtype': 'm.text', 'body': m});
          final cP = content.toNativeUtf8(allocator: malloc);
          final rP = room.toNativeUtf8(allocator: malloc);
          final res = sendMsg(h, rP, cP);
          final resStr = ps(res);
          fp(res);
          malloc.free(cP);
          malloc.free(rP);
          if (resStr.contains('"queued"') || resStr.contains('event_id')) {
            queued++;
          }
          print('CYCLE_SEND[$i] $m ${resStr.substring(0, resStr.length.clamp(0, 60))}');
          await Future.delayed(const Duration(milliseconds: 300));
        }
        // Confirm nothing reached the server while offline.
        await syncN(2);
        var before = 0;
        for (final r in findRooms()) {
          final events = await fetchMessages(r);
          before += events
              .map((e) => e['body']?.toString() ?? '')
              .where((b) => b.startsWith(marker))
              .length;
        }
        // Connectivity restores.
        await Process.run('iptables', [
          '-D', 'OUTPUT', '-p', 'tcp', '--dport', '8449',
          '-j', 'REJECT', '--reject-with', 'tcp-reset'
        ]);
        print('CYCLE_ONLINE (queued=$queued deliveredWhileOffline=$before)');
        final deadline =
            DateTime.now().add(const Duration(milliseconds: 90000));
        var delivered = 0;
        while (DateTime.now().isBefore(deadline)) {
          await syncN(1);
          delivered = 0;
          for (final r in findRooms()) {
            final events = await fetchMessages(r);
            delivered += events
                .map((e) => e['body']?.toString() ?? '')
                .where((b) => b.startsWith(marker))
                .length;
          }
          if (delivered >= 3) break;
          await Future.delayed(const Duration(milliseconds: 1500));
        }
        print('CYCLE_RESULT delivered=$delivered/3');
      }
    case 'flush-check':
      {
        final restored = isLoggedIn(h) != 0;
        if (!restored) {
          print('FLUSH_FAIL restore');
          exit(1);
        }
        var found = 0;
        final deadline =
            DateTime.now().add(const Duration(milliseconds: 60000));
        while (DateTime.now().isBefore(deadline)) {
          await syncN(1);
          final rooms = findRooms();
          found = 0;
          for (final room in rooms) {
            final events = await fetchMessages(room);
            final bodies =
                events.map((e) => e['body']?.toString() ?? '').toList();
            found += bodies.where((b) => b.startsWith(marker)).length;
          }
          if (found >= 3) break;
        }
        print('FLUSH delivered=$found/3');
      }
    case 'coldstart':
      {
        // Offline by construction (unshare --net). Session must restore from
        // the store, and get_messages must NOT hard-error (ticket-81(3),
        // REQ-MISC-026): first page returns events (possibly empty) with
        // fromCache:true.
        final restored = isLoggedIn(h);
        print('COLDSTART restored=$restored');
        final roomsC = findRooms();
        if (roomsC.isEmpty) {
          print('COLDSTART_FAIL no-room');
          exit(1);
        }
        final rP = roomsC.first.toNativeUtf8(allocator: malloc);
        getMessages(h, rP, nullptr, 50);
        malloc.free(rP);
        final json = await poll('messages', tries: 50);
        final decoded = jsonDecode(json);
        if (decoded is Map<String, dynamic> &&
            decoded.containsKey('error')) {
          print('COLDSTART_RESULT error=${decoded['error']}');
          exit(2);
        }
        final events =
            (decoded['events'] as List? ?? []).length;
        final fromCache = decoded['fromCache'] == true;
        print('COLDSTART_RESULT events=$events fromCache=$fromCache');
      }
    case 'pending':
      {
        // Diagnostics for the killed-send scenario: restore the session and
        // watch the persisted send queues for 3 minutes — a restore spawns
        // retry tasks, and exiting too early kills them mid-flight, so this
        // process must STAY ALIVE to observe their fate.
        final restored = isLoggedIn(h) != 0;
        print('PENDING_RESTORED restored=$restored');
        await syncN(2); // successful tick -> set_enabled(true) + reload
        final rooms = findRooms();
        String dump() {
          final buf = StringBuffer();
          for (final room in rooms) {
            final rP = room.toNativeUtf8(allocator: malloc);
            final res = pendingSends(h, rP);
            final resStr = ps(res);
            fp(res);
            malloc.free(rP);
            if (resStr != '[]') buf.write('$room $resStr ');
          }
          return buf.toString();
        }

        var last = '';
        final deadline = DateTime.now().add(const Duration(minutes: 3));
        while (DateTime.now().isBefore(deadline)) {
          await syncN(1);
          final d = dump();
          if (d != last) {
            print('PENDING_TICK ${DateTime.now().toIso8601String()} $d');
            last = d;
          }
          await Future.delayed(const Duration(seconds: 4));
        }
        print('PENDING_DONE final=${last.isEmpty ? "<empty>" : last}');
      }
    default:
      print('unknown mode $mode');
      exit(64);
  }
  destroy(h);
}
