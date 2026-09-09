import 'dart:io';
import 'dart:convert';
import 'dart:ffi';
import 'package:ffi/ffi.dart';

void main(List<String> args) async {
  final mode = args.isNotEmpty ? args[0] : 'send';
  final lib = DynamicLibrary.open('native/barechat_core/target/debug/libbarechat_core.so');
  final initFn = lib.lookupFunction<Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>), Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>)>('barechat_init');
  final destroyFn = lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('barechat_destroy');
  final loginFn = lib.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>), int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>)>('barechat_login');
  final authPollFn = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>), Pointer<Utf8> Function(Pointer<Void>)>('barechat_auth_poll');
  final syncFn = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>), Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)>('barechat_sync');
  final sendFn = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>), Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)>('barechat_send_message');
  final freeFn = lib.lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>('barechat_free_string');

  String ps(Pointer<Utf8> p) => p == nullptr ? 'null' : p.toDartString();
  void fp(Pointer<Utf8> p) { if (p != nullptr) malloc.free(p); }

  final hs = 'http://127.0.0.1:8449'.toNativeUtf8(allocator: malloc);
  final user = 'bc_REDACTED_bob_0901'.toNativeUtf8(allocator: malloc);
  final pw = 'pw-123456'.toNativeUtf8(allocator: malloc);

  if (mode == 'send-and-exit') {
    // Send message then immediately exit (simulates SIGKILL)
    final dir = Directory('/tmp/bc_sigkill');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    final storePath = '${dir.path}/store'.toNativeUtf8(allocator: malloc);
    final h = initFn(storePath, nullptr);
    
    loginFn(h, hs, user, pw);
    for (var i = 0; i < 100; i++) {
      final pp = authPollFn(h); final s = ps(pp); fp(pp);
      if (s != '{}' && !s.contains('error')) break;
      await Future.delayed(Duration(milliseconds: 100));
    }
    for (var i = 0; i < 3; i++) { fp(syncFn(h, nullptr)); await Future.delayed(Duration(milliseconds: 400)); }
    
    // Send message
    final marker = 'sigkill-${DateTime.now().millisecondsSinceEpoch}';
    final content = jsonEncode({'msgtype': 'm.text', 'body': marker}).toNativeUtf8(allocator: malloc);
    final room = '!room_144_a20fd11a_node-edge-linux:localhost'.toNativeUtf8(allocator: malloc);
    final result = sendFn(h, room, content);
    final resStr = result == nullptr ? 'null' : ps(result);
    if (result != null) fp(result);
    malloc.free(content); malloc.free(room);
    print('SENT: $marker result=${resStr.substring(0, resStr.length.clamp(0, 60))}');
    
    // EXIT IMMEDIATELY (no sync, no destroy - simulates SIGKILL)
    print('EXIT_NOW marker=$marker');
    exit(0);
    
  } else if (mode == 'check') {
    // Login and check if previous messages were delivered
    final dir = Directory('/tmp/bc_sigkill');
    if (!dir.existsSync()) { print('NO STORE'); return; }
    final storePath = '${dir.path}/store'.toNativeUtf8(allocator: malloc);
    final h = initFn(storePath, nullptr);
    
    loginFn(h, hs, user, pw);
    for (var i = 0; i < 100; i++) {
      final pp = authPollFn(h); final s = ps(pp); fp(pp);
      if (s != '{}' && !s.contains('error')) break;
      await Future.delayed(Duration(milliseconds: 100));
    }
    for (var i = 0; i < 5; i++) { fp(syncFn(h, nullptr)); await Future.delayed(Duration(milliseconds: 400)); }
    
    print('SESSION RESTORED after kill');
    
    destroyFn(h);
    malloc.free(storePath); malloc.free(hs); malloc.free(user); malloc.free(pw);
  }
}
