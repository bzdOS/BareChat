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
  final syncFn = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>), Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)>('barechat_sync');
  final sendFn = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>), Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)>('barechat_send_message');
  final freeFn = lib.lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>('barechat_free_string');
  final storeStateFn = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>), Pointer<Utf8> Function(Pointer<Void>)>('barechat_store_state');

  String ps(Pointer<Utf8> p) => p == nullptr ? 'null' : p.toDartString();
  void fp(Pointer<Utf8> p) { if (p != nullptr) malloc.free(p); }

  final hs = 'http://127.0.0.1:8449'.toNativeUtf8(allocator: malloc);
  final user = 'bc_REDACTED_bob_0901'.toNativeUtf8(allocator: malloc);
  final pw = 'pw-123456'.toNativeUtf8(allocator: malloc);

  // Phase 1: Login, send messages, get store state
  print('=== Phase 1: Login + Send ===');
  final dir = Directory('/tmp/bc_coldstart');
  if (dir.existsSync()) dir.deleteSync(recursive: true);
  dir.createSync(recursive: true);
  final storePath = '${dir.path}/store'.toNativeUtf8(allocator: malloc);
  final h = initFn(storePath, nullptr);
  
  final rc = loginFn(h, hs, user, pw);
  print('Login rc=$rc');
  
  for (var i = 0; i < 100; i++) {
    final pp = authPollFn(h);
    final s = ps(pp); fp(pp);
    if (s != '{}' && !s.contains('error')) break;
    await Future.delayed(Duration(milliseconds: 100));
  }
  
  // Sync
  for (var i = 0; i < 5; i++) { fp(syncFn(h, nullptr)); await Future.delayed(Duration(milliseconds: 400)); }
  
  // Send messages
  for (var i = 0; i < 3; i++) {
    final marker = 'coldstart-${DateTime.now().millisecondsSinceEpoch}';
    final content = jsonEncode({'msgtype': 'm.text', 'body': marker}).toNativeUtf8(allocator: malloc);
    final room = '!room_144_a20fd11a_node-edge-linux:localhost'.toNativeUtf8(allocator: malloc);
    final result = sendFn(h, room, content);
    final resStr = result == nullptr ? 'null' : ps(result);
    if (result != null) fp(result);
    malloc.free(content); malloc.free(room);
    print('  SENT[$i]: $marker');
    await Future.delayed(Duration(milliseconds: 200));
  }
  
  // Sync to flush
  for (var i = 0; i < 3; i++) { fp(syncFn(h, nullptr)); await Future.delayed(Duration(milliseconds: 300)); }
  
  // Get store state before kill
  final stateBefore = storeStateFn(h);
  print('Store state before kill: ${ps(stateBefore).substring(0, ps(stateBefore).length.clamp(0, 100))}');
  fp(stateBefore);
  
  destroyFn(h);
  malloc.free(storePath); malloc.free(hs); malloc.free(user); malloc.free(pw);
  
  // Phase 2: Restart with same store (simulates cold start)
  print('\n=== Phase 2: Cold start (restart with same store) ===');
  final storePath2 = '${dir.path}/store'.toNativeUtf8(allocator: malloc);
  final hs2 = 'http://127.0.0.1:8449'.toNativeUtf8(allocator: malloc);
  final user2 = 'bc_REDACTED_bob_0901'.toNativeUtf8(allocator: malloc);
  final pw2 = 'pw-123456'.toNativeUtf8(allocator: malloc);
  final h2 = initFn(storePath2, nullptr);
  
  final rc2 = loginFn(h2, hs2, user2, pw2);
  print('Login rc=$rc2');
  
  for (var i = 0; i < 100; i++) {
    final pp = authPollFn(h2);
    final s = ps(pp); fp(pp);
    if (s != '{}' && !s.contains('error')) break;
    await Future.delayed(Duration(milliseconds: 100));
  }
  
  // Sync after restart
  for (var i = 0; i < 5; i++) { fp(syncFn(h2, nullptr)); await Future.delayed(Duration(milliseconds: 400)); }
  
  // Get store state after restart
  final stateAfter = storeStateFn(h2);
  print('Store state after restart: ${ps(stateAfter).substring(0, ps(stateAfter).length.clamp(0, 100))}');
  fp(stateAfter);
  
  destroyFn(h2);
  malloc.free(storePath2); malloc.free(hs2); malloc.free(user2); malloc.free(pw2);
  
  print('\n=== DONE ===');
}
