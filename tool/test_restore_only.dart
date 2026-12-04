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
  final freeFn = lib.lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>('barechat_free_string');
  final backupStateFn = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>), Pointer<Utf8> Function(Pointer<Void>)>('barechat_backup_state');
  final recoverBackupFn = lib.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>), int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)>('barechat_recover_backup');

  String ps(Pointer<Utf8> p) => p == nullptr ? 'null' : p.toDartString();
  void fp(Pointer<Utf8> p) { if (p != nullptr) malloc.free(p); }

  Future<void> doSync(Pointer<Void> h) async {
    for (var i = 0; i < 5; i++) { final s = syncFn(h, nullptr); fp(s); await Future.delayed(Duration(milliseconds: 400)); }
  }

  final hs = 'http://127.0.0.1:8449'.toNativeUtf8(allocator: malloc);
  
  // Login on fresh store
  print('=== RESTORE TEST ===');
  final d = Directory('/tmp/bc_restore_only'); if (d.existsSync()) d.deleteSync(recursive: true); d.createSync(recursive: true);
  final h = initFn('${d.path}/s'.toNativeUtf8(allocator: malloc), nullptr);
  final u = 'bc_dev_alice_sandbox'.toNativeUtf8(allocator: malloc);
  final p = 'pw-123456'.toNativeUtf8(allocator: malloc);
  loginFn(h, hs, u, p); malloc.free(u); malloc.free(p);
  for (var i = 0; i < 100; i++) { final pp = authPollFn(h); final s = ps(pp); fp(pp); if (s != '{}' && !s.contains('error')) break; await Future.delayed(Duration(milliseconds: 100)); }
  await doSync(h);
  
  // Check backup state
  final bs = backupStateFn(h); print('Backup state: ${ps(bs)}'); fp(bs);
  
  // Recover with known key
  final key = 'EsTV TH6Z VTiY znau D8az JLJ1 25rn WqWp yiVP W3Sn feAE SmkE';
  final keyPtr = key.toNativeUtf8(allocator: malloc);
  final recRc = recoverBackupFn(h, keyPtr, 'recover_backup'.toNativeUtf8()); malloc.free(keyPtr); // REQ-ROOM-045: job slot name
  print('Recover rc=$recRc');
  
  // Poll for completion
  for (var i = 0; i < 50; i++) {
    final opPtr = 'recover_backup'.toNativeUtf8(allocator: malloc);
    final pp = jobPollFn(h, opPtr); final s = ps(pp); fp(pp); malloc.free(opPtr);
    if (s != '{}') { print('Recover result: ${s.substring(0, s.length.clamp(0,150))}'); break; }
    await Future.delayed(Duration(milliseconds: 500));
  }
  
  // Sync after restore
  await doSync(h);
  
  // Check backup state after restore
  final bs2 = backupStateFn(h); print('Backup state after: ${ps(bs2)}'); fp(bs2);
  
  destroyFn(h);
  malloc.free(hs);
  print('DONE');
}
