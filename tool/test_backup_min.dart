import 'dart:io';
import 'dart:convert';
import 'dart:ffi';
import 'package:ffi/ffi.dart';

void main() async {
  final lib = DynamicLibrary.open('native/barechat_core/target/debug/libbarechat_core.so');
  final initFn = lib.lookupFunction<Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>), Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>)>('barechat_init');
  final destroyFn = lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('barechat_destroy');
  final loginFn = lib.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>), int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>)>('barechat_login');
  final authPollFn = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>), Pointer<Utf8> Function(Pointer<Void>)>('barechat_auth_poll');
  final jobPollFn = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>), Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)>('barechat_job_poll');
  final syncFn = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>), Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)>('barechat_sync');
  final sendFn = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>), Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)>('barechat_send_message');
  final freeFn = lib.lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>('barechat_free_string');
  final backupStateFn = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>), Pointer<Utf8> Function(Pointer<Void>)>('barechat_backup_state');
  final enableBackupFn = lib.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Utf8>), int Function(Pointer<Void>, Pointer<Utf8>)>('barechat_enable_backup');
  final getRecoveryKeyFn = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>), Pointer<Utf8> Function(Pointer<Void>)>('barechat_ensure_history_backup');
  final recoverBackupFn = lib.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>), int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)>('barechat_recover_backup');

  String ps(Pointer<Utf8> p) => p == nullptr ? 'null' : p.toDartString();
  void fp(Pointer<Utf8> p) { if (p != nullptr) malloc.free(p); }

  Future<void> doSync(Pointer<Void> h) async {
    for (var i = 0; i < 5; i++) { final s = syncFn(h, nullptr); fp(s); await Future.delayed(Duration(milliseconds: 400)); }
  }

  final hs = 'http://127.0.0.1:8449'.toNativeUtf8(allocator: malloc);
  final room = '!room_144_a20fd11a_node-edge-linux:localhost';
  
  // STEP 1: Login, send, backup
  print('=== STEP 1: Backup ===');
  final d1 = Directory('/tmp/bc_bk3'); if (d1.existsSync()) d1.deleteSync(recursive: true); d1.createSync(recursive: true);
  final h1 = initFn('${d1.path}/s'.toNativeUtf8(allocator: malloc), nullptr);
  final u = 'bc_dev_alice_sandbox'.toNativeUtf8(allocator: malloc);
  final p = 'pw-123456'.toNativeUtf8(allocator: malloc);
  loginFn(h1, hs, u, p); malloc.free(u); malloc.free(p);
  for (var i = 0; i < 100; i++) { final pp = authPollFn(h1); final s = ps(pp); fp(pp); if (s != '{}' && !s.contains('error')) break; await Future.delayed(Duration(milliseconds: 100)); }
  await doSync(h1);
  
  for (var i = 0; i < 3; i++) {
    final m = 'bk-e2e-$i-${DateTime.now().millisecondsSinceEpoch}';
    final c = jsonEncode({'msgtype':'m.text','body':m}).toNativeUtf8(allocator: malloc);
    final r = room.toNativeUtf8(allocator: malloc);
    final res = sendFn(h1, r, c); if (res != null) fp(res);
    malloc.free(c); malloc.free(r);
  }
  print('Sent 3 messages');
  
  final bs = backupStateFn(h1); print('State: ${ps(bs)}'); fp(bs);
  final ebAlg = 'v1'.toNativeUtf8(allocator: malloc);
  final eb = enableBackupFn(h1, ebAlg); print('EnableBackup rc=$eb'); malloc.free(ebAlg);
  final rk = getRecoveryKeyFn(h1); final rks_raw = ps(rk); final rks = (jsonDecode(rks_raw) as Map)['recovery_key'] ?? rks_raw; print('RecoveryKey: ${rks.substring(0, rks.length.clamp(0,100))}'); fp(rk);
  await doSync(h1);
  final bs2 = backupStateFn(h1); print('State2: ${ps(bs2)}'); fp(bs2);
  destroyFn(h1);
  
  // STEP 2: Restore
  print('\n=== STEP 2: Restore ===');
  final d2 = Directory('/tmp/bc_res3'); if (d2.existsSync()) d2.deleteSync(recursive: true); d2.createSync(recursive: true);
  final h2 = initFn('${d2.path}/s'.toNativeUtf8(allocator: malloc), nullptr);
  final u2 = 'bc_dev_alice_sandbox'.toNativeUtf8(allocator: malloc);
  final p2 = 'pw-123456'.toNativeUtf8(allocator: malloc);
  loginFn(h2, hs, u2, p2); malloc.free(u2); malloc.free(p2);
  for (var i = 0; i < 100; i++) { final pp = authPollFn(h2); final s = ps(pp); fp(pp); if (s != '{}' && !s.contains('error')) break; await Future.delayed(Duration(milliseconds: 100)); }
  await doSync(h2);
  
  final rkPtr = rks.toNativeUtf8(allocator: malloc);
  final recRc = recoverBackupFn(h2, rkPtr, 'recover_backup'.toNativeUtf8()); malloc.free(rkPtr); // REQ-ROOM-045: job slot name
  print('Recover rc=$recRc');
  
  for (var i = 0; i < 30; i++) {
    final opPtr = 'recover_backup'.toNativeUtf8(allocator: malloc);
    final pp = jobPollFn(h2, opPtr); final s = ps(pp); fp(pp); malloc.free(opPtr);
    if (s != '{}') { print('Recover job: ${s.substring(0, s.length.clamp(0,120))}'); break; }
    await Future.delayed(Duration(milliseconds: 500));
  }
  
  await doSync(h2);
  destroyFn(h2);
  malloc.free(hs);
  print('\n=== DONE ===');
}
