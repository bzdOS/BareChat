import 'dart:io';
import 'dart:convert';
import 'dart:ffi';
import 'package:ffi/ffi.dart';
import 'package:barechat/backend/rust_sdk_backend.dart';

void main(List<String> args) async {
  final mode = args.isNotEmpty ? args[0] : 'sender';
  final hs = 'http://127.0.0.1:8449';
  final room = '!room_144_a20fd11a_node-edge-linux:localhost';
  final marker = args.length > 1 ? args[1] : 'test-${DateTime.now().millisecondsSinceEpoch}';

  if (mode == 'send-and-kill') {
    // Login, sync, send, exit immediately
    final dir = Directory('/tmp/bc_dur_sender');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    
    final client = BareChatClient(dbPath: '${dir.path}/store');
    await client.init();
    final rc = await client.login(hs, 'bc_dev_alice_REDACTED', 'pw-123456');
    print('LOGIN rc=$rc');
    
    // Sync to get keys
    for (var i = 0; i < 5; i++) {
      await client.sync();
      await Future.delayed(Duration(milliseconds: 400));
    }
    
    // Send message
    final result = await client.sendMessage(room, {'msgtype': 'm.text', 'body': marker});
    print('SEND result=$result marker=$marker');
    
    // EXIT IMMEDIATELY - simulate SIGKILL after send
    print('EXIT_NOW');
    exit(0);
    
  } else if (mode == 'receive') {
    // Login as bob, sync, check messages
    final dir = Directory('/tmp/bc_dur_receiver');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    
    final client = BareChatClient(dbPath: '${dir.path}/store');
    await client.init();
    final rc = await client.login(hs, 'bc_REDACTED_bob_0901', 'pw-123456');
    print('LOGIN rc=$rc');
    
    // Sync many times to get all messages
    for (var i = 0; i < 10; i++) {
      await client.sync();
      await Future.delayed(Duration(milliseconds: 500));
    }
    
    // Get messages
    final msgs = await client.getMessages(room, limit: 20);
    print('MESSAGES count=${msgs.length}');
    for (final m in msgs) {
      print('  body=${m['body'] ?? '?'} sender=${m['sender'] ?? '?'} type=${m['type'] ?? '?'}');
    }
    
    await client.destroy();
    
  } else if (mode == 'offline-send') {
    // Login, go "offline" (we'll use network namespaces), queue messages, restart
    final dir = Directory('/tmp/bc_dur_offline');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    
    final client = BareChatClient(dbPath: '${dir.path}/store');
    await client.init();
    final rc = await client.login(hs, 'bc_dev_alice_REDACTED', 'pw-123456');
    print('LOGIN rc=$rc');
    
    for (var i = 0; i < 3; i++) {
      await client.sync();
      await Future.delayed(Duration(milliseconds: 400));
    }
    
    // Queue multiple messages (they'll be encrypted and queued)
    for (var i = 0; i < 3; i++) {
      final m = 'offline-queue-${i}-${DateTime.now().millisecondsSinceEpoch}';
      final result = await client.sendMessage(room, {'msgtype': 'm.text', 'body': m});
      print('QUEUE $i: marker=$m result=$result');
      await Future.delayed(Duration(milliseconds: 100));
    }
    
    // Sync to flush
    for (var i = 0; i < 5; i++) {
      await client.sync();
      await Future.delayed(Duration(milliseconds: 300));
    }
    
    await client.destroy();
    print('OFFLINE_SEND_DONE');
  }
}
