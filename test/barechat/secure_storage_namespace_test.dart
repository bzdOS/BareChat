// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// A build installed beside the app must not see the app's keychain items; the
// app's own names and options must not move. The expected maps are written out
// in full: a changed option would hide the secrets users already stored.
import 'package:barechat/barechat/app/secure_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

const _appleDefaults = {
  'accountName': 'flutter_secure_storage_service',
  'accessibility': 'unlocked',
  'synchronizable': 'false',
  'useSecureEnclave': 'false',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<Map<String, String>> calls;
  late bool refuse;

  setUp(() {
    calls = [];
    refuse = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          final options = Map<String, String>.from(
            (call.arguments as Map)['options'] as Map,
          );
          calls.add(options);
          if (refuse && options['usesDataProtectionKeychain'] == 'true') {
            throw PlatformException(
              code: 'Unexpected security result code',
              details: errSecMissingEntitlement,
            );
          }
          return switch (call.method) {
            'readAll' => <String, String>{},
            'containsKey' => false,
            _ => null,
          };
        });
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  /// Every operation the storage has, so that no keychain call is left out.
  Future<List<Map<String, String>>> touch(
    TargetPlatform platform,
    String namespace,
  ) async {
    debugDefaultTargetPlatformOverride = platform;
    final s = openSecureStorage(namespace: namespace);
    calls.clear();
    await s.write(key: 'k', value: 'v');
    await s.read(key: 'k');
    await s.containsKey(key: 'k');
    await s.readAll();
    await s.delete(key: 'k');
    await s.deleteAll();
    return calls;
  }

  for (final (platform, extra) in [
    (TargetPlatform.macOS, {'usesDataProtectionKeychain': 'true'}),
    (TargetPlatform.iOS, <String, String>{}),
  ]) {
    // Only macOS has a second keychain to fall back to.
    for (final refused in [false, if (platform == TargetPlatform.macOS) true]) {
      test(
        '$platform, data protection keychain ${refused ? 'refused' : 'taken'}',
        () async {
          refuse = refused;
          for (final (namespace, service) in [
            ('', 'flutter_secure_storage_service'),
            ('im.barechat.trial', 'im.barechat.trial'),
          ]) {
            final seen = await touch(platform, namespace);
            expect(seen, isNotEmpty);
            for (final options in seen) {
              expect(options, {
                ..._appleDefaults,
                ...extra,
                if (options['usesDataProtectionKeychain'] == 'false')
                  'usesDataProtectionKeychain': 'false',
                'accountName': service,
              });
            }
          }
        },
      );
    }
  }

  test('without the argument the namespace of the build is used', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    await openSecureStorage().read(key: 'k');
    expect(calls.map((o) => o['accountName']).toSet(), {
      kKeychainNamespace.isEmpty
          ? 'flutter_secure_storage_service'
          : kKeychainNamespace,
    });
  });
}
