// START_AI_HEADER
// MODULE: test/barechat/support/room_writes.dart
// PURPOSE: Lets a widget test finish the room writes its taps started.
// INTERFACE: settleRoomWrites.
// END_AI_HEADER

import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter_test/flutter_test.dart';

// START_SETTLE_ROOM_WRITES
/// purpose: Finish every queued room write. A write started under the test's
///   fake clock needs both the real isolate's answer and a pump for its
///   continuation; left unfinished it holds its room's lane for every later
///   write of the file, so the next one never returns.
/// input: a test whose backend is the real Rust core.
Future<void> settleRoomWrites(WidgetTester tester) async {
  final backend = BareChatBackend().backend as RustSdkBackend;
  while (!backend.roomWrites.isIdle) {
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
  }
}
// END_SETTLE_ROOM_WRITES
