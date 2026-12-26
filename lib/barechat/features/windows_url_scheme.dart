// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: windows_url_scheme
// PURPOSE: on Windows the app says at start, in the user's own registry, that
//   it takes im.barechat: (the answer of a browser sign-in, links from
//   outside) and, where no other program does, matrix:. No installer does it.
// PUBLIC_API: registerWindowsUrlSchemes (the write); urlSchemeWrites (what to
//   write, without the system, for the tests)
// END_AI_HEADER

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

/// One string value under HKEY_CURRENT_USER; [name] '' is the key's default.
typedef RegistryValue = ({String key, String name, String value});

const _classes = r'Software\Classes';

String _exeName(String path) =>
    path.substring(path.lastIndexOf(RegExp(r'[\\/]')) + 1).toLowerCase();

/// The program a `shell\open\command` value starts.
String _program(String command) {
  final text = command.trim();
  if (text.startsWith('"')) {
    final end = text.indexOf('"', 1);
    return end < 0 ? text.substring(1) : text.substring(1, end);
  }
  final space = text.indexOf(' ');
  return space < 0 ? text : text.substring(0, space);
}

/// What [exe] has to write. [own] reads the user's values, [effective] the
/// command the system would run for a scheme, whoever registered it: matrix:
/// is another program's to keep, ours only when no one has it or it is a copy
/// of this app. Values already as wanted are left out.
List<RegistryValue> urlSchemeWrites({
  required String exe,
  required String? Function(String key, String name) own,
  required String? Function(String scheme) effective,
}) {
  final wanted = <RegistryValue>[];
  for (final scheme in const ['im.barechat', 'matrix']) {
    if (scheme == 'matrix') {
      final holder = effective(scheme);
      if (holder != null && _exeName(_program(holder)) != _exeName(exe)) {
        continue;
      }
    }
    final key = '$_classes\\$scheme';
    wanted.addAll([
      (key: key, name: '', value: 'URL:$scheme'),
      (key: key, name: 'URL Protocol', value: ''),
      (key: '$key\\shell\\open\\command', name: '', value: '"$exe" "%1"'),
    ]);
  }
  return [
    for (final v in wanted)
      if (own(v.key, v.name) != v.value) v,
  ];
}

const _currentUser = 0x80000001;
const _classesRoot = 0x80000000;
const _regSz = 1;
const _restrictToString = 0x00000002; // RRF_RT_REG_SZ

typedef _GetNative =
    Int32 Function(
      IntPtr,
      Pointer<Utf16>,
      Pointer<Utf16>,
      Uint32,
      Pointer<Uint32>,
      Pointer<Uint8>,
      Pointer<Uint32>,
    );
typedef _Get =
    int Function(
      int,
      Pointer<Utf16>,
      Pointer<Utf16>,
      int,
      Pointer<Uint32>,
      Pointer<Uint8>,
      Pointer<Uint32>,
    );
typedef _SetNative =
    Int32 Function(
      IntPtr,
      Pointer<Utf16>,
      Pointer<Utf16>,
      Uint32,
      Pointer<Uint8>,
      Uint32,
    );
typedef _Set =
    int Function(
      int,
      Pointer<Utf16>,
      Pointer<Utf16>,
      int,
      Pointer<Uint8>,
      int,
    );

/// Registers this program for its links. A registry that refuses is written to
/// the log and nothing else happens: the app starts without the registration.
void registerWindowsUrlSchemes() {
  try {
    final advapi = DynamicLibrary.open('advapi32.dll');
    final get = advapi.lookupFunction<_GetNative, _Get>('RegGetValueW');
    // creates the key on the way
    final set = advapi.lookupFunction<_SetNative, _Set>('RegSetKeyValueW');

    String? read(int root, String key, String name) => using((arena) {
      const bytes = 65536;
      final data = arena<Uint8>(bytes);
      final size = arena<Uint32>()..value = bytes;
      final status = get(
        root,
        key.toNativeUtf16(allocator: arena),
        name.toNativeUtf16(allocator: arena),
        _restrictToString,
        nullptr,
        data,
        size,
      );
      return status == 0 ? data.cast<Utf16>().toDartString() : null;
    });

    final writes = urlSchemeWrites(
      exe: Platform.resolvedExecutable,
      own: (key, name) => read(_currentUser, key, name),
      effective: (scheme) =>
          read(_classesRoot, '$scheme\\shell\\open\\command', ''),
    );
    for (final v in writes) {
      using((arena) {
        final text = v.value.toNativeUtf16(allocator: arena);
        final status = set(
          _currentUser,
          v.key.toNativeUtf16(allocator: arena),
          v.name.toNativeUtf16(allocator: arena),
          _regSz,
          text.cast<Uint8>(),
          (v.value.length + 1) * 2,
        );
        if (status != 0) {
          debugPrint('url scheme not registered: ${v.key}: error $status');
        }
      });
    }
  } catch (e) {
    debugPrint('url schemes not registered: $e');
  }
}
