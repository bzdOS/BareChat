// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Picked up by `flutter test` for every test under test/. Backend init()
// would otherwise load a locale outside each test's fake-async zone and
// starve the widget tests' own in-zone locale loads, so the init-time
// notification strings are stubbed here (notification text is covered by
// tests that call the loaders directly).
import 'dart:async';

import 'package:barechat/barechat/app/account_records.dart';
import 'package:barechat/barechat/app/app_dirs.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/app/unsent_reply.dart';
import 'package:barechat/barechat/domain/notification_strings.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

import 'barechat/support/memory_records.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  notificationInitStringsOverride = () async =>
      (categories: <DarwinNotificationCategory>[], openApp: 'BareChat');
  // Each test sets up directories and device records of its own.
  setUp(() {
    AppDirs.forget();
    DeviceRecords.instance = MemoryRecords();
    AccountRecords.reset();
    AccountRecords.make = (_) => MemoryRecords();
    AccountRecords.documents = () async => '/docs';
    forgetTakenReplies();
  });
  await testMain();
}
