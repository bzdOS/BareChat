import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:win32/win32.dart';

/// An extension on `Map<String, String>` to add support for specific
/// configuration options related to backward compatibility.
@visibleForTesting
extension OptionsExtension on Map<String, String> {
  /// Checks whether the `useBackwardCompatibility` flag is enabled in the map.
  ///
  /// Returns:
  /// - `true` if the value associated with the `useBackwardCompatibility` key
  ///   is not `'false'`.
  /// - `false` otherwise.
  bool get useBackwardCompatibility =>
      this['useBackwardCompatibility'] != 'false';
}

/// The `FlutterSecureStorageWindows` class provides a Windows-specific
/// implementation of the `FlutterSecureStoragePlatform` interface.
///
/// This implementation uses a combination of a backward-compatible storage
/// mechanism and a platform-specific storage backend.
class FlutterSecureStorageWindows extends FlutterSecureStoragePlatform {
  /// Creates an instance of `FlutterSecureStorageWindows` with default
  /// configurations for both backward compatibility and platform-specific
  /// storage.
  FlutterSecureStorageWindows()
      : this._(
          MethodChannelFlutterSecureStorage(),
          DpapiJsonFileMapStorage(),
        );

  /// Internal constructor to initialize `FlutterSecureStorageWindows` with
  /// custom implementations for backward compatibility and platform-specific
  /// storage.
  ///
  /// Parameters:
  /// - [_backwardCompatible]: The storage mechanism used for backward
  ///   compatibility.
  /// - [_storage]: The platform-specific storage backend for Windows.
  FlutterSecureStorageWindows._(
    this._backwardCompatible,
    this._storage,
  );

  /// The storage implementation used for backward compatibility.
  final FlutterSecureStoragePlatform _backwardCompatible;

  /// The platform-specific storage implementation for Windows, using DPAPI.
  final MapStorage _storage;

  // BareChat patch: see PATCH.md.
  static Future<void> _last = Future<void>.value();

  /// Runs [call] after the calls made before it. All values lie in one file
  /// that a call reads, changes and writes back whole: of two calls at once the
  /// later one would write back a file without the change of the other.
  static Future<T> _inTurn<T>(Future<T> Function() call) {
    final turn = _last.then((_) => call());
    _last = turn.then<void>((_) {}, onError: (Object _) {});
    return turn;
  }

  /// Registers this plugin.
  static void registerWith() {
    FlutterSecureStoragePlatform.instance = FlutterSecureStorageWindows();
  }

  @override
  Future<bool> containsKey({
    required String key,
    required Map<String, String> options,
  }) =>
      _inTurn(() async {
        final map = await _storage.load(options);
        if (map.containsKey(key)) {
          return true;
        }

        if (options.useBackwardCompatibility) {
          return _backwardCompatible.containsKey(key: key, options: options);
        }

        return false;
      });

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) =>
      _inTurn(() async {
        final map = await _storage.load(options);
        final initialSize = map.length;
        map.remove(key);
        if (map.length != initialSize) {
          await _storage.save(map, options);
        }

        if (options.useBackwardCompatibility) {
          await _backwardCompatible.delete(key: key, options: options);
        }
      });

  @override
  Future<void> deleteAll({required Map<String, String> options}) =>
      _inTurn(() async {
        await _storage.clear(options);

        if (options.useBackwardCompatibility) {
          await _backwardCompatible.deleteAll(options: options);
        }
      });

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) =>
      _inTurn(() async {
        final map = await _storage.load(options);

        var result = map[key];
        if (options.useBackwardCompatibility) {
          if (result == null) {
            final compatible =
                await _backwardCompatible.read(key: key, options: options);
            if (compatible != null) {
              // Write back now, so the value should be retrieved from JSON file
              // next.
              result = map[key] = compatible;
              await _storage.save(map, options);
            }
          }

          // Clear old entry.
          await _backwardCompatible.delete(key: key, options: options);
        }

        return result;
      });

  @override
  Future<Map<String, String>> readAll({
    required Map<String, String> options,
  }) =>
      _inTurn(() async {
        final map = await _storage.load(options);
        if (!options.useBackwardCompatibility) {
          // Just return a map.
          return map;
        }

        final compatible = await _backwardCompatible.readAll(options: options);

        if (compatible.isEmpty) {
          return map;
        }

        for (final entry in compatible.entries) {
          map.putIfAbsent(entry.key, () => entry.value);
        }

        // Write back now, so the value should be retrieved from JSON file next.
        await _storage.save(map, options);

        // Clear old entries.
        await _backwardCompatible.deleteAll(options: options);

        return map;
      });

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) =>
      _inTurn(() async {
        final map = await _storage.load(options);
        map[key] = value;
        await _storage.save(map, options);

        if (options.useBackwardCompatibility) {
          // Clear old entry.
          await _backwardCompatible.delete(key: key, options: options);
        }
      });
}

/// Creates a custom instance of `FlutterSecureStorageWindows` for testing.
///
/// This factory function is annotated with `@visibleForTesting` to indicate
/// its intended use in testing scenarios. It allows specifying custom
/// implementations for backward compatibility and platform-specific storage.
///
/// Parameters:
/// - [backwardCompatible]: A custom implementation of
///   `FlutterSecureStoragePlatform` for backward-compatible storage behavior.
/// - [mapStorage]: A custom implementation of `MapStorage` for Windows secure
///   storage functionality.
///
/// Returns:
/// - An instance of `FlutterSecureStorageWindows` configured with the given
///   `backwardCompatible` and `mapStorage` implementations.
@visibleForTesting
FlutterSecureStorageWindows createFlutterSecureStorageWindows(
  FlutterSecureStoragePlatform backwardCompatible,
  MapStorage mapStorage,
) =>
    FlutterSecureStorageWindows._(backwardCompatible, mapStorage);

@visibleForTesting

/// An abstract class that defines the interface for map-based storage
/// implementations.
abstract class MapStorage {
  /// Loads a map of key-value pairs from the storage medium.
  ///
  /// Parameters:
  /// - [options]: A map of options to customize the load operation.
  FutureOr<Map<String, String>> load(Map<String, String> options);

  /// Saves a map of key-value pairs to the storage medium.
  ///
  /// Parameters:
  /// - [data]: A map containing the data to save.
  /// - [options]: A map of options to customize the save operation.
  FutureOr<void> save(Map<String, String> data, Map<String, String> options);

  /// Clears all key-value pairs from the storage medium.
  ///
  /// Parameters:
  /// - [options]: A map of options to customize the clear operation.
  FutureOr<void> clear(Map<String, String> options);
}

/// The file name used to store encrypted JSON data.
///
/// This constant is exposed for testing purposes.
@visibleForTesting
const String encryptedJsonFileName = 'flutter_secure_storage.dat';

/// A `MapStorage` implementation that uses DPAPI (Data Protection API) for
/// encryption and stores data in a JSON file on disk.
///
/// This implementation is specific to Windows platforms.
///
/// BareChat patch (see PATCH.md): the file is replaced whole, never written in
/// place; one that cannot be read is an error, not an empty one; one that
/// cannot be decrypted is set aside, not deleted, and its values come back as
/// soon as it can be.
@visibleForTesting
class DpapiJsonFileMapStorage extends MapStorage {
  /// Creates an instance of `DpapiJsonFileMapStorage`. The arguments replace,
  /// for a test, the place of the file and DPAPI itself.
  DpapiJsonFileMapStorage({
    Future<String> Function()? filePath,
    Uint8List Function(Uint8List)? protect,
    Uint8List Function(Uint8List)? unprotect,
  })  : _filePath = filePath ?? _defaultFilePath,
        _protect = protect ?? _dpapiProtect,
        _unprotect = unprotect ?? _dpapiUnprotect;

  final Future<String> Function() _filePath;
  final Uint8List Function(Uint8List) _protect;
  final Uint8List Function(Uint8List) _unprotect;

  /// How often, and how long apart, a file that another program holds for a
  /// moment (a virus scanner, a backup) is tried.
  static const _attempts = 20;
  static const _pause = Duration(milliseconds: 50);

  /// The canonical path to the encrypted JSON file, in the application's
  /// support directory.
  static Future<String> _defaultFilePath() async {
    final appDataDirectory = await getApplicationSupportDirectory();

    return path.canonicalize(
      path.join(
        appDataDirectory.path,
        encryptedJsonFileName,
      ),
    );
  }

  static Future<T> _patiently<T>(Future<T> Function() act) async {
    for (var attempt = 1;; attempt++) {
      try {
        return await act();
      } on PathNotFoundException {
        rethrow;
      } on FileSystemException {
        if (attempt == _attempts) rethrow;
        await Future<void>.delayed(_pause);
      }
    }
  }

  static Future<Uint8List?> _bytesOf(File file) async {
    try {
      return await _patiently(file.readAsBytes);
    } on PathNotFoundException {
      return null;
    }
  }

  Map<String, String> _decode(Uint8List encrypted) {
    final decoded = jsonDecode(utf8.decode(_unprotect(encrypted)));
    if (decoded is! Map) {
      throw const FormatException('JSON is not an object.');
    }
    return {
      for (final e
          in decoded.entries.where((x) => x.key is String && x.value is String))
        e.key as String: e.value as String,
    };
  }

  @override
  FutureOr<Map<String, String>> load(Map<String, String> options) async {
    final file = File(await _filePath());
    final encrypted = await _bytesOf(file);
    var data = <String, String>{};
    if (encrypted != null) {
      try {
        data = _decode(encrypted);
      } on Exception catch (e) {
        final aside = await _setAside(file);
        debugPrint('Failed to decrypt data: $e The file is kept: $aside');
        rethrow;
      }
    }
    return _withSetAside(file, data);
  }

  /// Moves [file] out of the way of the next write and returns its new path.
  Future<String> _setAside(File file) async {
    var aside = '${file.path}.unreadable';
    if (File(aside).existsSync()) {
      // Only the first one is tried again; the later ones are kept.
      aside = '$aside-${DateTime.now().millisecondsSinceEpoch}';
    }
    await _patiently(() => file.rename(aside));
    return aside;
  }

  /// [data] with the values of a file set aside earlier, if it can be read by
  /// now. A value written since then stays.
  Future<Map<String, String>> _withSetAside(
    File file,
    Map<String, String> data,
  ) async {
    final aside = File('${file.path}.unreadable');
    if (!aside.existsSync()) return data;
    final Map<String, String> old;
    try {
      old = _decode(await _patiently(aside.readAsBytes));
    } on Exception {
      return data;
    }
    final all = {...old, ...data};
    await _write(file, all);
    await _patiently(aside.delete);
    return all;
  }

  @override
  FutureOr<void> save(
    Map<String, String> data,
    Map<String, String> options,
  ) async =>
      _write(File(await _filePath()), data);

  /// A stop at any moment leaves either the old file or the new one.
  Future<void> _write(File file, Map<String, String> data) async {
    final encrypted = _protect(utf8.encode(jsonEncode(data)));
    await file.parent.create(recursive: true);
    final next = File('${file.path}.new');
    await _patiently(() => next.writeAsBytes(encrypted, flush: true));
    await _patiently(() => next.rename(file.path));
  }

  @override
  FutureOr<void> clear(Map<String, String> options) async {
    final file = File(await _filePath());
    for (final name in ['', '.new', '.unreadable']) {
      try {
        await _patiently(File('${file.path}$name').delete);
      } on PathNotFoundException {
        // Nothing to clear.
      }
    }
  }
}

Uint8List _dpapiProtect(Uint8List data) =>
    _dpapi(data, 'CryptProtectData()', (given, made) {
      return CryptProtectData(
        given,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        0,
        made,
      );
    });

Uint8List _dpapiUnprotect(Uint8List data) =>
    _dpapi(data, 'CryptUnprotectData()', (given, made) {
      return CryptUnprotectData(
        given,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        0,
        made,
      );
    });

/// Calls one of the two DPAPI functions on [data] and copies out what it made.
Uint8List _dpapi(
  Uint8List data,
  String name,
  int Function(Pointer<CRYPT_INTEGER_BLOB>, Pointer<CRYPT_INTEGER_BLOB>) call,
) =>
    using((alloc) {
      final bytes = alloc<Uint8>(data.length);
      bytes.asTypedList(data.length).setAll(0, data);

      // Specify size of the struct explicitly.
      final given =
          alloc.allocate<CRYPT_INTEGER_BLOB>(sizeOf<CRYPT_INTEGER_BLOB>());
      given.ref.cbData = data.length;
      given.ref.pbData = bytes;
      final made =
          alloc.allocate<CRYPT_INTEGER_BLOB>(sizeOf<CRYPT_INTEGER_BLOB>());

      if (call(given, made) == 0) {
        throw WindowsException(GetLastError(), message: 'Failure on $name');
      }
      if (made.ref.pbData.address == NULL) {
        throw WindowsException(ERROR_OUTOFMEMORY, message: 'Failure on $name');
      }
      try {
        return Uint8List.fromList(
          made.ref.pbData.asTypedList(made.ref.cbData),
        );
      } finally {
        if (LocalFree(made.ref.pbData).address != NULL) {
          debugPrint(
            'Failed to LocalFree with: 0x${GetLastError().toHexString(32)}',
          );
        }
      }
    });
