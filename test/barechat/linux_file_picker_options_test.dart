// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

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
}
