// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:io';

import 'package:path/path.dart' as path;

// START_REMAP_FLAGS
// purpose: The CARGO_ENCODED_RUSTFLAGS a release build of the core needs so that
//   the library carries no host path: cargo home -> /cargo, rustc sysroot ->
//   /rustc, repository root -> /barechat.
// intent: Existing flags are kept and ours appended (never replaced); the result
//   depends only on the three paths, so the cargo cache stays stable. Dart twin of
//   scripts/core_remap_flags.sh and native/core_remap_flags.cmake.
// END_REMAP_FLAGS

const _unitSeparator = '\x1f';

/// Appends the three `--remap-path-prefix` pairs to [existing] (an encoded
/// flag string, `\x1f` between arguments). Pairs already present are not
/// added twice. A path with two spellings can be passed twice.
String appendRemapFlags({
  required String existing,
  required List<String> cargoHome,
  required List<String> sysroot,
  required List<String> repoRoot,
}) {
  final args = existing.isEmpty ? <String>[] : existing.split(_unitSeparator);
  void add(List<String> froms, String to) {
    for (final from in froms.toSet()) {
      final flag = '--remap-path-prefix=$from=$to';
      if (!args.contains(flag)) args.add(flag);
    }
  }

  add(cargoHome, '/cargo');
  add(sysroot, '/rustc');
  add(repoRoot, '/barechat');
  return args.join(_unitSeparator);
}

/// The existing encoded flags of the process: CARGO_ENCODED_RUSTFLAGS, else
/// RUSTFLAGS split on whitespace (cargo ignores RUSTFLAGS once the encoded
/// variable is set, so it has to be folded in).
String existingRustFlags(Map<String, String> env) {
  final encoded = env['CARGO_ENCODED_RUSTFLAGS'];
  if (encoded != null && encoded.isNotEmpty) return encoded;
  final plain = env['RUSTFLAGS'] ?? '';
  return plain.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).join(_unitSeparator);
}

String _cargoHome(Map<String, String> env) {
  final ch = env['CARGO_HOME'];
  if (ch != null && ch.isNotEmpty) return ch;
  final home = env['HOME'] ?? env['USERPROFILE'];
  if (home == null || home.isEmpty) {
    throw Exception('neither CARGO_HOME nor HOME is set');
  }
  return path.join(home, '.cargo');
}

List<String> _spellings(String p) {
  final out = <String>[p];
  try {
    final real = Directory(p).resolveSymbolicLinksSync();
    if (real != p) out.add(real);
  } on FileSystemException {
    // a path that does not exist has one spelling
  }
  if (Platform.isWindows) {
    out.addAll([for (final s in out.toList()) s.replaceAll('\\', '/')]);
  }
  return out;
}

/// Flags for the real environment: [sysroot] is the output of
/// `rustc --print sysroot` of the toolchain that builds, [repoRoot] the
/// repository root, [base] the environment cargo will start from, with
/// whatever flags the caller (e.g. the Android environment) already set in it.
String remapFlagsFor({
  required Map<String, String> base,
  required String sysroot,
  required String repoRoot,
}) {
  return appendRemapFlags(
    existing: existingRustFlags(base),
    cargoHome: _spellings(_cargoHome(base)),
    sysroot: _spellings(sysroot),
    repoRoot: _spellings(repoRoot),
  );
}
