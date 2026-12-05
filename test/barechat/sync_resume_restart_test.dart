// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Counts how often the native sync loop is (re)started.
class _CountingBackend implements MatrixBackend {
  int syncStarts = 0;

  @override
  Future<void> syncStart({String? since}) async => syncStarts++;

  @override
  Future<BCSyncResult?> syncPoll() async => null;

  @override
  String? get userId => '@me:localhost';

  @override
  Future<List<BCRoom>> getRooms() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _lifecycle(AppLifecycleState state) async {
  final data = const StringCodec().encodeMessage(
    'AppLifecycleState.${state.name}',
  );
  await TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage('flutter/lifecycle', data, (_) {});
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<(SyncUseCase, _CountingBackend)> started(WidgetTester tester) async {
    final backend = _CountingBackend();
    final useCase = SyncUseCase(backend);
    useCase.start();
    await tester.pump(const Duration(milliseconds: 100));
    expect(backend.syncStarts, 1, reason: 'precondition: start() starts once');
    return (useCase, backend);
  }

  testWidgets('a focus round trip (inactive -> resumed) does not restart sync',
      (tester) async {
    final (useCase, backend) = await started(tester);
    await _lifecycle(AppLifecycleState.inactive);
    await _lifecycle(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 100));
    expect(backend.syncStarts, 1);
    useCase.stop();
  });

  testWidgets('a desktop minimise (hidden -> resumed) does not restart sync',
      (tester) async {
    final (useCase, backend) = await started(tester);
    await _lifecycle(AppLifecycleState.inactive);
    await _lifecycle(AppLifecycleState.hidden);
    await _lifecycle(AppLifecycleState.inactive);
    await _lifecycle(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 100));
    expect(backend.syncStarts, 1);
    useCase.stop();
  });

  testWidgets('paused -> resumed restarts sync exactly once', (tester) async {
    final (useCase, backend) = await started(tester);
    await _lifecycle(AppLifecycleState.paused);
    await _lifecycle(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 100));
    expect(backend.syncStarts, 2);
    useCase.stop();
  });

  testWidgets('the Android way back (paused, hidden, inactive, resumed) '
      'restarts once, and a later focus flap does not', (tester) async {
    final (useCase, backend) = await started(tester);
    await _lifecycle(AppLifecycleState.inactive);
    await _lifecycle(AppLifecycleState.hidden);
    await _lifecycle(AppLifecycleState.paused);
    await _lifecycle(AppLifecycleState.hidden);
    await _lifecycle(AppLifecycleState.inactive);
    await _lifecycle(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 100));
    expect(backend.syncStarts, 2);
    await _lifecycle(AppLifecycleState.inactive);
    await _lifecycle(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 100));
    expect(backend.syncStarts, 2);
    useCase.stop();
  });

  testWidgets('focus flapping 10 times causes no restart', (tester) async {
    final (useCase, backend) = await started(tester);
    for (var i = 0; i < 10; i++) {
      await _lifecycle(AppLifecycleState.inactive);
      await _lifecycle(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(backend.syncStarts, 1);
    useCase.stop();
  });
}
