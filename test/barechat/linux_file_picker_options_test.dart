// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_LINUX_FILE_PICKER_OPTIONS_TEST
// purpose: The portal OpenFile options the app sends: current_folder as
//   NUL-terminated UTF-8 bytes, and a handle_token that is unique per call
//   (sequential and interleaved), since the portal names the Request object
//   after it and a repeated token collides on one Request path.
// input: LinuxFilePickerWithParent.buildOpenOptions.
// output: plain expectations; one shared token, or a token the portal would
//   reject as an object path element, turns them red.
// sideEffects: none (no session bus, no portal).
// END_LINUX_FILE_PICKER_OPTIONS_TEST

// ignore_for_file: depend_on_referenced_packages
// Reason: dbus is pinned transitively by file_picker, which this test drives.

import 'dart:convert' show utf8;
import 'dart:io' show Platform;

import 'package:barechat/barechat/features/linux_file_picker.dart';
import 'package:dbus/dbus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:file_picker/src/linux/filters.dart';
import 'package:flutter_test/flutter_test.dart';

List<int> folderBytes(Map<String, DBusValue> options) {
  final value = options['current_folder'] as DBusArray;
  expect(value.signature.value, 'ay');
  return value.children.map((c) => (c as DBusByte).value).toList();
}

String tokenOf(Map<String, DBusValue> options) =>
    (options['handle_token']! as DBusString).value;

void main() {
  final filters = Filter(FileType.any, null).toDBusArray();

  test('current_folder carries the path as UTF-8 bytes with a trailing NUL',
      () {
    final options = LinuxFilePickerWithParent.buildOpenOptions(
      allowMultiple: false,
      filters: filters,
      currentFolder: '/tmp/pickdir',
    );
    expect(folderBytes(options), <int>[...utf8.encode('/tmp/pickdir'), 0]);
  });

  test('the start folder defaults to HOME when nothing was picked yet', () {
    final options = LinuxFilePickerWithParent.buildOpenOptions(
      allowMultiple: true,
      filters: filters,
    );
    final bytes = folderBytes(options);
    expect(bytes.last, 0);
    expect(
      utf8.decode(bytes.sublist(0, bytes.length - 1)),
      Platform.environment['HOME'],
    );
    expect((options['multiple']! as DBusBoolean).value, isTrue);
  });

  test('handle_token is unique across sequential OpenFile options', () {
    final tokens = <String>{};
    for (var i = 0; i < 20; i++) {
      tokens.add(tokenOf(LinuxFilePickerWithParent.buildOpenOptions(
        allowMultiple: false,
        filters: filters,
      )));
    }
    expect(tokens, hasLength(20));
  });

  test('handle_token is unique across interleaved (parallel) calls', () async {
    final options = await Future.wait(<Future<Map<String, DBusValue>>>[
      for (var i = 0; i < 20; i++)
        Future<Map<String, DBusValue>>(
          () => LinuxFilePickerWithParent.buildOpenOptions(
            allowMultiple: false,
            filters: filters,
          ),
        ),
    ]);
    expect(options.map(tokenOf).toSet(), hasLength(options.length));
  });

  test('handle_token is a portal-valid object path element', () {
    final token = tokenOf(LinuxFilePickerWithParent.buildOpenOptions(
      allowMultiple: false,
      filters: filters,
    ));
    expect(token, matches(RegExp(r'^[A-Za-z0-9_]+$')));
    expect(token.length, lessThanOrEqualTo(255));
  });
}
