import 'dart:io';
import 'dart:convert';
import 'dart:ffi';
import 'package:ffi/ffi.dart';

// Exact copies from phase1_e2ee.dart (underscore-prefixed are library-private)
typedef _InitN = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _InitD = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _DestroyN = Void Function(Pointer<Void>);
typedef _DestroyD = void Function(Pointer<Void>);
typedef _LoginN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _LoginD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _AuthPollN = Pointer<Utf8> Function(Pointer<Void>);
typedef _Pointer<Utf8> Function(Pointer<Void>) = Pointer<Utf8> Function(Pointer<Void>);
typedef _JobPollN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>) = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SyncN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SyncD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SendN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SendD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _FreeN = Void Function(Pointer<Utf8>);
typedef _FreeD = void Function(Pointer<Utf8>);
typedef _BackupStateN = Pointer<Utf8> Function(Pointer<Void>);
typedef _BackupStateD = Pointer<Utf8> Function(Pointer<Void>);
typedef _EnableBackupN = Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _EnableBackupD = int Function(Pointer<Void>, Pointer<Utf8>);
typedef _GetRecoveryKeyN = Pointer<Utf8> Function(Pointer<Void>);
typedef _GetRecoveryKeyD = Pointer<Utf8> Function(Pointer<Void>);

String ptrStr(Pointer<Utf8> p) => p == nullptr ? 'null' : p.toDartString();
void freeP(Pointer<Utf8> p) { if (p != nullptr) malloc.free(p); }

Future<String> awaitAuth(Pointer<void> h, Pointer<Utf8> Function(Pointer<Void>) poll) async {
  for (var i = 0; i < 200; i++) {
    final p = poll(h); final s = ptrStr(p); freeP(p);
    if (s != '{}' && !s.contains('error')) return s;
    await Future.delayed(Duration(milliseconds: 100));
  }
  return '{"error":"timeout"}';
}

Future<String> awaitJob(Pointer<void> h, Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>) poll, String op) async {
  final opPtr = op.toNativeUtf8(allocator: malloc);
  try {
    for (var i = 0; i < 200; i++) {
      final p = poll(h, opPtr); final s = ptrStr(p); freeP(p);
      if (s != '{}') return s;
      await Future.delayed(Duration(milliseconds: 100));
    }
    return '{"error":"timeout"}';
  } finally { malloc.free(opPtr); }
}

void main() async {
  final lib = DynamicLibrary.open('native/barechat_core/target/debug/libbarechat_core.so');
  final init = lib.lookupFunction<_InitN, _InitD>('barechat_init');
  final destroy = lib.lookupFunction<_DestroyN, _DestroyD>('barechat_destroy');
  final loginFn = lib.lookupFunction<_LoginN, _LoginD>('barechat_login');
  final authPoll = lib.lookupFunction<_AuthPollN, _Pointer<Utf8> Function(Pointer<Void>)>('barechat_auth_poll');
  final jobPoll = lib.lookupFunction<_JobPollN, _Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)>('barechat_job_poll');
  final syncFn = lib.lookupFunction<_SyncN, _SyncD>('barechat_sync');
  final sendMsg = lib.lookupFunction<_SendN, _SendD>('barechat_send_message');
  final freeStr = lib.lookupFunction<_FreeN, _FreeD>('barechat_free_string');
  final backupStateFn = lib.lookupFunction<_BackupStateN, _BackupStateD>('barechat_backup_state');
  final enableBackupFn = lib.lookupFunction<_EnableBackupN, _EnableBackupD>('barechat_enable_backup');
  final getRecoveryKeyFn = lib.lookupFunction<_GetRecoveryKeyN, _GetRecoveryKeyD>('barechat_ensure_history_backup');
  final _recoverBackupFnRaw = lib.lookupFunction<_RecoverBackupFnRawN, _RecoverBackupFnRawD>('barechat_recover_backup');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _recoverBackupFnOp = 'recover_backup'.toNativeUtf8();
  int recoverBackupFn(Pointer<Void> a0, Pointer<Utf8> a1) => _recoverBackupFnRaw(a0, a1, _recoverBackupFnOp);

  final hs = 'http://127.0.0.1:8449';
  final hsPtr = hs.toNativeUtf8(allocator: malloc);
  final room = '!room_144_a20fd11a_node-edge-linux:localhost';

  // === STEP 1: Login, send messages, enable backup, get recovery key ===
  print('=== STEP 1: Create backup ===');
  final dir1 = Directory('/tmp/bc_backup_e2e');
  if (dir1.existsSync()) dir1.deleteSync(recursive: true);
  dir1.createSync(recursive: true);
  final h1 = init('${dir1.path}/store'.toNativeUtf8(allocator: malloc), nullptr);

  final u1 = 'bc_dev_alice_sandbox'.toNativeUtf8(allocator: malloc);
  final p1 = 'pw-123456'.toNativeUtf8(allocator: malloc);
  loginFn(h1, hsPtr, u1, p1);
  malloc.free(u1); malloc.free(p1);
  await awaitAuth(h1, authPoll);
  for (var i = 0; i < 5; i++) { freeStr(syncFn(h1, nullptr)); await Future.delayed(Duration(milliseconds: 400)); }

  // Send history messages
  for (var i = 0; i < 3; i++) {
    final marker = 'backup-e2e-$i-${DateTime.now().millisecondsSinceEpoch}';
    final content = jsonEncode({'msgtype': 'm.text', 'body': marker});
    final cPtr = content.toNativeUtf8(allocator: malloc);
    final rPtr = room.toNativeUtf8(allocator: malloc);
    final result = sendMsg(h1, rPtr, cPtr);
    if (result != null) freeStr(result);
    malloc.free(cPtr); malloc.free(rPtr);
  }
  print('Sent 3 history messages');

  // Check backup state
  final bs = backupStateFn(h1);
  print('Backup state: ${ptrStr(bs)}');
  freeStr(bs);

  // Enable backup
  final ebAlg = 'v1'.toNativeUtf8(allocator: malloc);
  final ebRc = enableBackupFn(h1, ebAlg);
  freeStr(ebAlg);
  print('Enable backup rc=$ebRc');

  // Get recovery key
  final rk = getRecoveryKeyFn(h1);
  final recoveryKey = ptrStr(rk);
  print('Recovery key: ${recoveryKey.substring(0, recoveryKey.length.clamp(0, 100))}');
  freeStr(rk);

  // Sync to complete backup upload
  for (var i = 0; i < 10; i++) { freeStr(syncFn(h1, nullptr)); await Future.delayed(Duration(milliseconds: 300)); }
  
  // Check backup state after upload
  final bs2 = backupStateFn(h1);
  print('Backup state (after upload): ${ptrStr(bs2)}');
  freeStr(bs2);
  
  destroy(h1);

  // === STEP 2: New client, restore from recovery key ===
  print('\n=== STEP 2: Restore on new device ===');
  final dir2 = Directory('/tmp/bc_restore_e2e');
  if (dir2.existsSync()) dir2.deleteSync(recursive: true);
  dir2.createSync(recursive: true);
  final h2 = init('${dir2.path}/store'.toNativeUtf8(allocator: malloc), nullptr);

  final u2 = 'bc_dev_alice_sandbox'.toNativeUtf8(allocator: malloc);
  final p2 = 'pw-123456'.toNativeUtf8(allocator: malloc);
  loginFn(h2, hsPtr, u2, p2);
  malloc.free(u2); malloc.free(p2);
  await awaitAuth(h2, authPoll);
  for (var i = 0; i < 5; i++) { freeStr(syncFn(h2, nullptr)); await Future.delayed(Duration(milliseconds: 400)); }

  // Recover from backup
  final recKeyPtr = recoveryKey.toNativeUtf8(allocator: malloc);
  final recRc = recoverBackupFn(h2, recKeyPtr);
  malloc.free(recKeyPtr);
  print('Recover rc=$recRc');

  // Poll for recovery completion
  for (var i = 0; i < 30; i++) {
    handle JobPollD poll, String op) async {
  final opPtr = op.toNativeUtf8(allocator: malloc);
  try {
    for (var i = 0; i < 200; i++) {
      final p = poll(h2, opPtr); final s = ptrStr(p); freeP(p);
      if (s != '{}') return s;
      await Future.delayed(Duration(milliseconds: 100));
    }
    return '{"error":"timeout"}';
  } finally { malloc.free(opPtr); }
}

  for (var i = 0; i < 30; i++) {
    final opPtr = 'recover_backup'.toNativeUtf8(allocator: malloc);
    final p = jobPoll(h2, opPtr); final rj = ptrStr(p); freeP(p); malloc.free(opPtr);(h2, jobPoll, 'recover_backup');
    if (!rj.contains('timeout')) {
      print('Recover result: ${rj.substring(0, rj.length.clamp(0, 120))}');
      break;
    }
    await Future.delayed(Duration(milliseconds: 500));
  }

  // Sync to get messages
  for (var i = 0; i < 10; i++) { freeStr(syncFn(h2, nullptr)); await Future.delayed(Duration(milliseconds: 300)); }

  // Check if old messages are readable
  print('\n=== STEP 3: Verify decryption ===');
  final roomPtr = room.toNativeUtf8(allocator: malloc);
  // Use getMessages if available, or check via job poll
  print('Checking messages via sync...');

  destroy(h2);
  malloc.free(hsPtr);
  print('\n=== DONE ===');
}

// REQ-ROOM-045: raw bindings with the trailing job-slot-name argument.
typedef _RecoverBackupFnRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _RecoverBackupFnRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
