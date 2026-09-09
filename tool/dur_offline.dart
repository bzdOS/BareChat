import 'dart:io';
import 'dart:convert';
import 'dart:ffi';
import 'package:ffi/ffi.dart';

void main() async {
  final lib = DynamicLibrary.open('native/barechat_core/target/debug/libbarechat_core.so');
  // Use same typedefs as phase1_e2ee.dart
  final init = lib.lookupFunction<Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>), Pointer<void> Function(Pointer<Utf8>, Pointer<Utf8>)>('barechat_init');
  final destroy = lib.lookupFunction<void Function(Pointer<Void>), void Function(Pointer<void>)>('barechat_destroy');
  final loginFn = lib.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>), int Function(Pointer<void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>)>('barechat_login');
  final authPoll = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>), Pointer<Utf8> Function(Pointer<void>)>('barechat_auth_poll');
  final syncFn = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>), Pointer<Utf8> Function(Pointer<void>, Pointer<Utf8>)>('barechat_sync');
  final sendMsg = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>), Pointer<Utf8> Function(Pointer<void>, Pointer<Utf8>, Pointer<Utf8>)>('barechat_send_message');
  final freeStr = lib.lookupFunction<void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>('barechat_free_string');

  final dbPath = '/tmp/bc_dur_offline.store'.toNativeUtf8(allocator: malloc);
  final hs = 'http://127.0.0.1:8449'.toNativeUtf8(allocator: malloc);
  final h = init(dbPath, nullptr);
  
  final u = 'bc_dev_alice_REDACTED'.toNativeUtf8(allocator: malloc);
  final p = 'pw-123456'.toNativeUtf8(allocator: malloc);
  final rc = loginFn(h, hs, u, p);
  malloc.free(u); malloc.free(p);
  print('LOGIN rc=$rc');
  
  // Poll auth
  for (var i = 0; i < 100; i++) {
    final pp = authPoll(h);
    final s = pp.toDartString(); freeStr(pp);
    if (s != '{}' && !s.contains('error')) break;
    await Future.delayed(Duration(milliseconds: 100));
  }
  
  // Sync while online to get keys
  for (var i = 0; i < 5; i++) {
    final s = syncFn(h, nullptr);
    final str = s.toDartString(); freeStr(s);
    await Future.delayed(Duration(milliseconds: 400));
  }
  print('SYNCED online');
  
  // NOW: network is blocked. Send messages (should queue)
  final room = '!room_144_a20fd11a_node-edge-linux:localhost';
  for (var i = 0; i < 3; i++) {
    final marker = 'offline-queue-$i-${DateTime.now().millisecondsSinceEpoch}';
    final content = jsonEncode({'msgtype': 'm.text', 'body': marker});
    final cPtr = content.toNativeUtf8(allocator: malloc);
    final rPtr = room.toNativeUtf8(allocator: malloc);
    final result = sendMsg(h, rPtr, cPtr);
    final resStr = result == nullptr ? 'null' : result.toDartString();
    if (result != nullptr) freeStr(result);
    print('SEND[$i] marker=$marker result=${resStr.substring(0, resStr.length.clamp(0, 80))}');
    malloc.free(cPtr); malloc.free(rPtr);
    await Future.delayed(Duration(milliseconds: 200));
  }
  
  // Try to sync while offline (should fail/timeout)
  for (var i = 0; i < 3; i++) {
    final s = syncFn(h, nullptr);
    final str = s.toDartString(); freeStr(s);
    print('SYNC_OFFLINE[$i]: ${str.substring(0, str.length.clamp(0, 80))}');
    await Future.delayed(Duration(milliseconds: 500));
  }
  
  destroy(h);
  malloc.free(dbPath); malloc.free(hs);
  print('OFFLINE_SEND_DONE');
}
