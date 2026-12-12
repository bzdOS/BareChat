// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// macOS ends an app at the first microphone or camera access when the matching
// usage string is missing from its Info.plist; the entitlements only allow the
// access. The 0.6.0 build had the entitlements for the microphone, the camera
// and the location but none of the strings, while voice messages (record),
// calls (getUserMedia) and sharing a place (geolocator) are on for macOS. This
// test reads the files that ship and keeps every capability named in the macOS
// entitlements files paired with its usage strings in macos/Runner/Info.plist,
// so a capability cannot be added or kept without its string again.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _infoPlist = 'macos/Runner/Info.plist';
const _entitlementFiles = <String>[
  'macos/Runner/DebugProfile.entitlements',
  'macos/Runner/Release.entitlements',
];

/// Capability entitlement -> the Info.plist keys macOS reads for it.
const _usageKeysByEntitlement = <String, List<String>>{
  'com.apple.security.device.audio-input': ['NSMicrophoneUsageDescription'],
  'com.apple.security.device.camera': ['NSCameraUsageDescription'],
  'com.apple.security.personal-information.location': [
    'NSLocationUsageDescription',
    'NSLocationWhenInUseUsageDescription',
  ],
};

String _withoutComments(String plist) =>
    plist.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');

/// Every `<key>` name of a plist, in file order.
List<String> _keyNames(String plist) => RegExp(
  r'<key>\s*([^<]+?)\s*</key>',
).allMatches(_withoutComments(plist)).map((m) => m.group(1)!).toList();

/// `<key>` name -> its `<string>` value, for the keys whose value is a string.
Map<String, String> _stringValues(String plist) => {
  for (final m in RegExp(
    r'<key>\s*([^<]+?)\s*</key>\s*<string>([^<]*)</string>',
  ).allMatches(_withoutComments(plist)))
    m.group(1)!: m.group(2)!.trim(),
};

void main() {
  final info = File(_infoPlist).readAsStringSync();
  final usage = _stringValues(info);

  test('the macOS Info.plist is read: it has its bundle keys', () {
    expect(
      _keyNames(info),
      containsAll(['CFBundleIdentifier', 'NSPrincipalClass']),
    );
  });

  for (final path in _entitlementFiles) {
    test('$path: every capability has its usage strings in Info.plist', () {
      final declared = _keyNames(File(path).readAsStringSync());
      expect(declared, isNotEmpty, reason: '$path was not parsed');
      for (final entry in _usageKeysByEntitlement.entries) {
        if (!declared.contains(entry.key)) continue;
        for (final key in entry.value) {
          expect(
            usage[key],
            isNotNull,
            reason:
                '$path declares ${entry.key} but $_infoPlist has no $key: '
                'macOS ends the app at the first use of the capability',
          );
          expect(
            usage[key],
            isNotEmpty,
            reason: '$key in $_infoPlist is empty: macOS shows it to the user',
          );
        }
      }
    });
  }

  test('the capabilities the app uses on macOS are declared in the release '
      'entitlements', () {
    final declared = _keyNames(
      File('macos/Runner/Release.entitlements').readAsStringSync(),
    );
    // voice messages and calls: microphone; video calls and photos: camera;
    // sharing a place: location. Without them the usage strings are dead text.
    expect(declared, containsAll(_usageKeysByEntitlement.keys));
  });
}
