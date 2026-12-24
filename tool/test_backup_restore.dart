import 'dart:io';
import 'dart:convert';
import 'dart:ffi';
import 'package:ffi/ffi.dart';

// Copy exact typedefs from phase1_e2ee.dart
typedef _InitN = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _InitD = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _DestroyN = Void Function(Pointer<Void>);
typedef _DestroyD = void Function(Pointer<Void>);
typedef _LoginN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _LoginD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _AuthPollN = Pointer<Utf8> Function(Pointer<Void>);
typedef _AuthPollD = Pointer<Utf8> Function(Pointer<Void>);
typedef _JobPollN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _JobPollD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SyncN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SyncD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SendN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SendD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _FreeN = Void Function(Pointer<Utf8>);
typedef _FreeD = void Function(Pointer<Utf8>);
typedef _EnableEncN = Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _EnableEncD = int Function(Pointer<Void>, Pointer<Utf8>);
typedef _InviteUserN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _InviteUserD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _JoinRoomN = Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _JoinRoomD = int Function(Pointer<Void>, Pointer<Utf8>);
typedef _GetMessagesN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32);
typedef _GetMessagesD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, int);
typedef _BackupStateN = Pointer<Utf8> Function(Pointer<Void>);
typedef _BackupStateD = Pointer<Utf8> Function(Pointer<Void>);
typedef _EnableBackupN = Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _EnableBackupD = int Function(Pointer<Void>, Pointer<Utf8>);
typedef _GetRecoveryKeyN = Pointer<Utf8> Function(Pointer<Void>);
typedef _GetRecoveryKeyD = Pointer<Utf8> Function(Pointer<Void>);

String ptrStr(Pointer<Utf8> p) => p == nullptr ? 'null' : p.toDartString();
void freeP(Pointer<Utf8> p) { if (p != nullptr) malloc.free(p); }

Future<String> awaitAuth(Pointer<void> h, AuthPollD poll) async {
  for (var i = 0; i < 200; i++) {
    final p = poll(h);
    final s = ptrStr(p); freeP(p);
    if (s != '{}' && !s.contains('error')) return s;
    await Future.delayed(Duration(milliseconds: 100));
  }
  return '{"error":"timeout"}';
}

Future<String> awaitJob(Pointer<void> h, JobPollD poll, String op) async {
  final opPtr = op.toNativeUtf8(allocator: malloc);
  try {
    for (var i = 0; i < 200; i++) {
      final p = poll(h, opPtr);
      final s = ptrStr(p); freeP(p);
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
  final authPoll = lib.lookupFunction<_AuthPollN, _AuthPollD>('barechat_auth_poll');
  final jobPoll = lib.lookupFunction<_JobPollN, _JobPollD>('barechat_job_poll');
  final syncFn = lib.lookupFunction<_SyncN, _SyncD>('barechat_sync');
  final sendMsg = lib.lookupFunction<_SendN, _SendD>('barechat_send_message');
  final freeStr = lib.lookupFunction<_FreeN, _FreeD>('barechat_free_string');
  final _createRoomRaw = lib.lookupFunction<_CreateRoomRawN, _CreateRoomRawD>('barechat_create_room');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _createRoomOp = 'create_room'.toNativeUtf8();
  int createRoom(Pointer<Void> a0, Pointer<Utf8> a1, Pointer<Utf8> a2, int a3, Pointer<Utf8> a4, int a5) => _createRoomRaw(a0, a1, a2, a3, a4, a5, _createRoomOp);
  final enableEnc = lib.lookupFunction<_EnableEncN, _EnableEncD>('barechat_enable_encryption');
  final inviteUser = lib.lookupFunction<_InviteUserN, _InviteUserD>('barechat_invite_user');
  final joinRoom = lib.lookupFunction<_JoinRoomN, _JoinRoomD>('barechat_join_room');
  final getMessages = lib.lookupFunction<_GetMessagesN, _GetMessagesD>('barechat_get_messages');
  final backupState = lib.lookupFunction<_BackupStateN, _BackupStateD>('barechat_backup_state');
  final enableBackup = lib.lookupFunction<_EnableBackupN, _EnableBackupD>('barechat_enable_backup');
  final getRecoveryKey = lib.lookupFunction<_GetRecoveryKeyN, _GetRecoveryKeyD>('barechat_ensure_history_backup');
  final _recoverBackupRaw = lib.lookupFunction<_RecoverBackupRawN, _RecoverBackupRawD>('barechat_recover_backup');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _recoverBackupOp = 'recover_backup'.toNativeUtf8();
  int recoverBackup(Pointer<Void> a0, Pointer<Utf8> a1) => _recoverBackupRaw(a0, a1, _recoverBackupOp);

  final hs = 'http://127.0.0.1:8449';
  final hsPtr = hs.toNativeUtf8(allocator: malloc);
  
  // Step 1: Login, create room, send messages, enable backup
  print('=== Step 1: Create backup ===');
  final dir1 = Directory('/tmp/bc_backup_test');
  if (dir1.existsSync()) dir1.deleteSync(recursive: true);
  dir1.createSync(recursive: true);
  
  final h1 = init('${dir1.path}/store'.toNativeUtf8(allocator: malloc), nullptr);
  final u = 'bc_dev_alice_sandbox'.toNativeUtf8(allocator: malloc);
  final p = 'pw-123456'.toNativeUtf8(allocator: malloc);
  loginFn(h1, hsPtr, u, p);
  malloc.free(u); malloc.free(p);
  
  await awaitAuth(h1, authPoll);
  for (var i = 0; i < 5; i++) { freeStr(syncFn(h1, nullptr)); await Future.delayed(Duration(milliseconds: 400)); }
  
  // Send some messages to create history
  final room = '!room_144_a20fd11a_node-edge-linux:localhost';
  for (var i = 0; i < 3; i++) {
    final marker = 'backup-test-$i-${DateTime.now().millisecondsSinceEpoch}';
    final content = jsonEncode({'msgtype': 'm.text', 'body': marker});
    final cPtr = content.toNativeUtf8(allocator: malloc);
    final rPtr = room.toNativeUtf8(allocator: malloc);
    final result = sendMsg(h1, rPtr, cPtr);
    if (result != null) freeStr(result);
    malloc.free(cPtr); malloc.free(rPtr);
    await Future.delayed(Duration(milliseconds: 200));
  }
  
  // Check backup state
  final bs = backupState(h1);
  print('Backup state: ${ptrStr(bs)}');
  freeStr(bs);
  
  // Enable backup — rc only (i32) since the ABI dropped its string return
  final ebAlg = 'v1'.toNativeUtf8(allocator: malloc);
  final ebResult = enableBackup(h1, ebAlg);
  malloc.free(ebAlg);
  print('Enable backup rc: $ebResult');
  
  // Get recovery key
  final rk = getRecoveryKey(h1);
  final recoveryKey = ptrStr(rk);
  print('Recovery key: ${recoveryKey.substring(0, recoveryKey.length.clamp(0, 80))}');
  freeStr(rk);
  
  // Sync to complete backup
  for (var i = 0; i < 5; i++) { freeStr(syncFn(h1, nullptr)); await Future.delayed(Duration(milliseconds: 400)); }
  
  // Check backup state again
  final bs2 = backupState(h1);
  print('Backup state (after enable): ${ptrStr(bs2)}');
  freeStr(bs2);
  
  destroy(h1);
  
  // Step 2: New client, restore from recovery key
  print('\n=== Step 2: Restore from recovery key ===');
  final dir2 = Directory('/tmp/bc_restore_test');
  if (dir2.existsSync()) dir2.deleteSync(recursive: true);
  dir2.createSync(recursive: true);
  
  final h2 = init('${dir2.path}/store'.toNativeUtf8(allocator: malloc), nullptr);
  final u2 = 'bc_dev_alice_sandbox'.toNativeUtf8(allocator: malloc);
  final p2 = 'pw-123456'.toNativeUtf8(allocator: malloc);
  loginFn(h2, hsPtr, u2, p2);
  malloc.free(u2); malloc.free(p2);
  
  await awaitAuth(h2, authPoll);
  for (var i = 0; i < 5; i++) { freeStr(syncFn(h2, nullptr)); await Future.delayed(Duration(milliseconds: 400)); }
  
  // Try to recover backup
  final recResult = recoverBackup(h2, hsPtr);
  print('Recover result: ${ptrStr(recResult).substring(0, ptrStr(recResult).length.clamp(0, 120))}');
  freeStr(recResult);
  
  // Poll for recovery completion
  for (var i = 0; i < 20; i++) {
    final rj = awaitJob(h2, jobPoll, 'recover_backup');
    if (!rj.contains('timeout')) {
      print('Recover job: ${rj.substring(0, rj.length.clamp(0, 120))}');
      break;
    }
    await Future.delayed(Duration(milliseconds: 500));
  }
  
  // Check if messages are readable
  final rPtr = room.toNativeUtf8(allocator: malloc);
  getMessages(h2, rPtr, nullptr, 10);
  final mj = awaitJob(h2, jobPoll, 'messages');
  final events = (jsonDecode(mj) as Map<String, dynamic>)['events'] as List? ?? [];
  print('Restored messages: ${events.length}');
  for (final e in events) {
    final m = e as Map<String, dynamic>;
    final body = m['body']?.toString() ?? '?';
    print('  body=${body.substring(0, body.length.clamp(0, 60))}');
  }
  malloc.free(rPtr);
  
  destroy(h2);
  malloc.free(hsPtr);
  print('\n=== DONE ===');
}

// REQ-ROOM-045: raw bindings with the trailing job-slot-name argument.
typedef _CreateRoomRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32, Pointer<Utf8>, Int32, Pointer<Utf8>);
typedef _CreateRoomRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, int, Pointer<Utf8>, int, Pointer<Utf8>);
typedef _RecoverBackupRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _RecoverBackupRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
