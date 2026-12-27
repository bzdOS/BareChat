// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-MISC-039 (a key that could not be stored is not lost without a trace):
// on a macOS build with no keychain-access-groups entitlement the data
// protection keychain refuses every write with -34018, and the secret must
// still be stored and found again.
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/app/secure_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _secret = 'sk-fake-NEVER-PRINT-0123456789';

/// What the macOS plugin throws for errSecMissingEntitlement.
PlatformException _missingEntitlement() => PlatformException(
  code: 'Unexpected security result code',
  message: 'Code: -34018, Message: A required entitlement isn\'t present.',
  details: -34018,
);

/// A keychain in memory. [refuseWrites] throws the given error on write and
/// delete, like the data protection keychain of an unentitled build.
class _Keychain extends FlutterSecureStorage {
  _Keychain({this.refuseWrites, this.refuseReads});
  final m = <String, String>{};
  final PlatformException? refuseWrites;
  final PlatformException? refuseReads;
  @override
  Future<String?> read({required String key, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async {
    if (refuseReads != null) throw refuseReads!;
    return m[key];
  }

  @override
  Future<void> write({required String key, required String? value, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async {
    if (refuseWrites != null) throw refuseWrites!;
    m[key] = value!;
  }

  @override
  Future<void> delete({required String key, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async {
    if (refuseWrites != null) throw refuseWrites!;
    m.remove(key);
  }

  @override
  Future<Map<String, String>> readAll({dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async => {...m};

  @override
  Future<void> deleteAll({dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async {
    if (refuseWrites != null) throw refuseWrites!;
    m.clear();
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('KeychainFallbackStorage', () {
    test('a keychain that accepts the write keeps the secret there only', () async {
      final primary = _Keychain(), fallback = _Keychain();
      final s = KeychainFallbackStorage(primary: primary, fallback: fallback);
      await s.write(key: 'k', value: _secret);
      expect(primary.m, {'k': _secret});
      expect(fallback.m, isEmpty);
      expect(await s.read(key: 'k'), _secret);
    });

    test('a write refused with -34018 goes to the file keychain and reads back', () async {
      final primary = _Keychain(refuseWrites: _missingEntitlement()), fallback = _Keychain();
      final s = KeychainFallbackStorage(primary: primary, fallback: fallback);
      await s.write(key: 'k', value: _secret);
      expect(primary.m, isEmpty);
      expect(fallback.m, {'k': _secret});
      expect(await s.read(key: 'k'), _secret);
      expect(await s.containsKey(key: 'k'), isTrue);
    });

    test('a refusal that is read as -34018 from the message text alone is also a fallback', () async {
      final primary = _Keychain(refuseWrites: PlatformException(code: 'Unexpected security result code', message: 'Code: -34018, Message: x')), fallback = _Keychain();
      await KeychainFallbackStorage(primary: primary, fallback: fallback).write(key: 'k', value: 'v');
      expect(fallback.m, {'k': 'v'});
    });

    test('any other write error still reaches the caller and nothing is stored in the fallback', () async {
      final other = PlatformException(code: 'Unexpected security result code', message: 'Code: -25293', details: -25293);
      final primary = _Keychain(refuseWrites: other), fallback = _Keychain();
      final s = KeychainFallbackStorage(primary: primary, fallback: fallback);
      await expectLater(s.write(key: 'k', value: _secret), throwsA(same(other)));
      expect(fallback.m, isEmpty);
    });

    test('a secret found only in the file keychain is read, and the data protection one wins when both have it', () async {
      final primary = _Keychain(), fallback = _Keychain();
      fallback.m['old'] = 'from-file';
      fallback.m['both'] = 'from-file';
      primary.m['both'] = 'from-dp';
      final s = KeychainFallbackStorage(primary: primary, fallback: fallback);
      expect(await s.read(key: 'old'), 'from-file');
      expect(await s.read(key: 'both'), 'from-dp');
      expect(await s.read(key: 'none'), isNull);
      expect(await s.containsKey(key: 'none'), isFalse);
    });

    test('a read refused with -34018 falls to the file keychain, other read errors reach the caller', () async {
      final fallback = _Keychain()..m['k'] = 'v';
      final s = KeychainFallbackStorage(primary: _Keychain(refuseReads: _missingEntitlement()), fallback: fallback);
      expect(await s.read(key: 'k'), 'v');
      final other = PlatformException(code: 'x', details: -1);
      await expectLater(KeychainFallbackStorage(primary: _Keychain(refuseReads: other), fallback: fallback).read(key: 'k'), throwsA(same(other)));
    });

    test('delete clears both keychains, also when the data protection one refuses with -34018', () async {
      final primary = _Keychain(), fallback = _Keychain();
      primary.m['k'] = 'a';
      fallback.m['k'] = 'b';
      await KeychainFallbackStorage(primary: primary, fallback: fallback).delete(key: 'k');
      expect(primary.m, isEmpty);
      expect(fallback.m, isEmpty);

      final refusing = _Keychain(refuseWrites: _missingEntitlement());
      final fb = _Keychain()..m['k'] = 'b';
      await KeychainFallbackStorage(primary: refusing, fallback: fb).delete(key: 'k');
      expect(fb.m, isEmpty);
    });

    test('deleting a secret that is not there is no error on a build both keychains refuse with -34018', () async {
      KeychainFallbackStorage storage(_Keychain file) => KeychainFallbackStorage(
        primary: _Keychain(refuseWrites: _missingEntitlement()),
        fallback: file,
      );
      final nothing = _Keychain(refuseWrites: _missingEntitlement());
      await storage(nothing).delete(key: 'k');
      await storage(nothing).deleteAll();

      // A secret that is still there after the refusal was not deleted.
      final kept = _Keychain(refuseWrites: _missingEntitlement())..m['k'] = 'b';
      await expectLater(storage(kept).delete(key: 'k'), throwsA(isA<PlatformException>()));
      await expectLater(storage(kept).deleteAll(), throwsA(isA<PlatformException>()));

      // Any other refusal still reaches the caller.
      final other = _Keychain(refuseWrites: PlatformException(code: 'x', details: -25293));
      await expectLater(storage(other).delete(key: 'k'), throwsA(isA<PlatformException>()));
    });

    test('write with a null value deletes', () async {
      final primary = _Keychain()..m['k'] = 'a', fallback = _Keychain()..m['k'] = 'b';
      await KeychainFallbackStorage(primary: primary, fallback: fallback).write(key: 'k', value: null);
      expect(primary.m, isEmpty);
      expect(fallback.m, isEmpty);
    });

    test('readAll merges both keychains, deleteAll empties both', () async {
      final primary = _Keychain()..m.addAll({'a': '1', 'c': 'dp'}), fallback = _Keychain()..m.addAll({'b': '2', 'c': 'file'});
      final s = KeychainFallbackStorage(primary: primary, fallback: fallback);
      expect(await s.readAll(), {'a': '1', 'b': '2', 'c': 'dp'});
      await s.deleteAll();
      expect(primary.m, isEmpty);
      expect(fallback.m, isEmpty);
    });
  });

  group('openSecureStorage', () {
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('macOS gets the fallback storage, every other platform the plain one', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(openSecureStorage(), isA<KeychainFallbackStorage>());
      for (final p in [TargetPlatform.iOS, TargetPlatform.android, TargetPlatform.linux, TargetPlatform.windows]) {
        debugDefaultTargetPlatformOverride = p;
        expect(openSecureStorage(), isNot(isA<KeychainFallbackStorage>()), reason: '$p');
      }
    });
  });

  group('the agent key on a build without the keychain entitlement', () {
    test('saveKey is true and the key is there for the next AgentStore, as after a restart', () async {
      final primary = _Keychain(refuseWrites: _missingEntitlement()), fallback = _Keychain();
      final first = AgentStore(secure: KeychainFallbackStorage(primary: primary, fallback: fallback));
      expect(await first.saveKey(' $_secret '), isTrue);
      final second = AgentStore(secure: KeychainFallbackStorage(primary: primary, fallback: fallback));
      expect(await second.hasKey(), isTrue);
    });

    test('without the fallback the same save is reported as not stored (what the owner saw)', () async {
      final primary = _Keychain(refuseWrites: _missingEntitlement());
      expect(await AgentStore(secure: primary).saveKey(_secret), isFalse);
    });
  });
}
