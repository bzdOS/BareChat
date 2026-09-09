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
  final freeFn = lib.lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>('barechat_free_string');

  String ps(Pointer<Utf8> p) => p == nullptr ? 'null' : p.toDartString();
  void fp(Pointer<Utf8> p) { if (p != nullptr) malloc.free(p); }

  final hs = 'http://127.0.0.1:8449'.toNativeUtf8(allocator: malloc);
  
  // Login to a FRESH store (not the same as Linux Bob)
  final storeDir = Directory('/tmp/bc_fresh_login');
  if (storeDir.existsSync()) storeDir.deleteSync(recursive: true);
  storeDir.createSync(recursive: true);
  
  final storePath = '${storeDir.path}/store'.toNativeUtf8(allocator: malloc);
  final h = initFn(storePath, nullptr);
  
  final u = 'bc_dev_alice_REDACTED'.toNativeUtf8(allocator: malloc);
  final p = 'pw-123456'.toNativeUtf8(allocator: malloc);
  final rc = loginFn(h, hs, u, p);
  malloc.free(u); malloc.free(p);
  print('LOGIN rc=$rc');
  
  for (var i = 0; i < 100; i++) {
    final pp = authPollFn(h);
    final s = ps(pp); fp(pp);
    if (s != '{}' && !s.contains('error')) {
      print('AUTH OK');
      break;
    }
    await Future.delayed(Duration(milliseconds: 100));
  }
  
  for (var i = 0; i < 5; i++) {
    final s = syncFn(h, nullptr); fp(s);
    await Future.delayed(Duration(milliseconds: 400));
  }
  
  destroyFn(h);
  malloc.free(storePath); malloc.free(hs);
  print('DONE store=${storeDir.path}');
}
