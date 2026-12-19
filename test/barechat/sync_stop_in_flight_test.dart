// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// stop() must stop a poll that is already in flight: when its answer arrives
// it leaves no timer behind and polls nothing more, and stop() + start() while
// a poll is in flight leaves exactly one loop.

import 'dart:async';

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend {
  int polls = 0;
  bool failing = false;
  // The first poll's answer is held here; later polls answer at once.
  final Completer<BCSyncResult?> first = Completer<BCSyncResult?>();

  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() {
    polls++;
    if (polls == 1) return first.future;
    if (failing) return Future.error(Exception('down'));
    return Future.value(null);
  }

  @override
  String? get userId => '@me:localhost';
  @override
  Future<List<BCRoom>> getRooms() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('stop() while a poll is in flight: no further poll, no timer left',
      (tester) async {
    final backend = _Backend();
    final useCase = SyncUseCase(backend);
    useCase.start();
    await tester.pump(const Duration(milliseconds: 1100));
    expect(backend.polls, 1, reason: 'precondition: the poll is in flight');

    useCase.stop();
    backend.first.complete(null);
    await tester.pump();
    expect(backend.polls, 1);
    // No time advance: flutter_test fails the test here if the finished poll
    // left a timer pending.
  });

  testWidgets('stop() while a poll is in flight: nothing polls later',
      (tester) async {
    final backend = _Backend();
    final useCase = SyncUseCase(backend);
    useCase.start();
    await tester.pump(const Duration(milliseconds: 1100));
    useCase.stop();
    backend.first.complete(null);
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    expect(backend.polls, 1);
  });

  testWidgets('stop() while a failing poll is in flight: no backoff timer left',
      (tester) async {
    final backend = _Backend();
    final useCase = SyncUseCase(backend);
    useCase.start();
    await tester.pump(const Duration(milliseconds: 1100));
    expect(backend.polls, 1);

    useCase.stop();
    backend.first.completeError(Exception('down'));
    await tester.pump();
    expect(backend.polls, 1);
  });

  testWidgets('stop() then start() while a poll is in flight: one loop only',
      (tester) async {
    final backend = _Backend();
    final useCase = SyncUseCase(backend);
    useCase.start();
    await tester.pump(const Duration(milliseconds: 1100));
    expect(backend.polls, 1);

    useCase.stop();
    useCase.start();
    backend.first.complete(null);
    await tester.pump();
    final before = backend.polls;
    // The fallback poll of a backend without a wake source is one per 2 s:
    // one loop polls twice in 4.1 s, two loops would poll four times.
    await tester.pump(const Duration(milliseconds: 4100));
    expect(backend.polls - before, 2);

    useCase.stop();
    await tester.pump();
  });
}
