// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Fail loudly when the native core is absent, instead of quietly testing less.
///
/// Nine test files across this suite guard their native-backed groups with
///
///     skip: soAvailable ? false : 'SKIP: $soPath not built — run native/build.sh first'
///
/// Each of those is individually reasonable: a contributor who has not built the
/// Rust core should not be met with a wall of red. Collectively they are how a
/// broken product hides behind a green suite. Measured on 2026-08-28 in an agent's
/// fresh worktree that lacked `libbarechat_core.so`: **32 tests moved from passed
/// to skipped and the runner still printed "All tests passed!"** — 1703 passed,
/// 34 skipped, exit 0, no warning anywhere that a third of the backend surface had
/// not been exercised.
///
/// That is not hypothetical damage. This project shipped for weeks with end-to-end
/// encryption that never completed a `/keys/claim` — two real clients could not
/// decrypt each other at all — while the suite stayed green. Every test that could
/// have caught it runs through the FFI backend, and every one of them belongs to
/// the class that silently disappears when the `.so` is missing. An instrument that
/// hides its own target class is worse than no instrument, because it also supplies
/// the confidence.
///
/// So this file makes the absence of the core a first-class failure with a name.
/// The escape hatch is deliberate and deliberately explicit: set
/// `BARECHAT_ALLOW_NO_CORE=1` to acknowledge that this run proves less. Opting out
/// then appears in the shell history and in CI configuration, where a reviewer can
/// see it — unlike the previous behaviour, which opted out by default and told
/// nobody.
///
/// CI is unaffected: `.github/workflows/build.yml` runs
/// `cargo build --manifest-path native/barechat_core/Cargo.toml` before the suite,
/// so the library is there. This guard is for everywhere else — fresh worktrees,
/// spawned agents, a clean clone — which is precisely where the false green
/// appeared.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The same path the nine guarded files compute, kept in one place here so a
/// future move of the build output cannot leave the guard pointing at nothing
/// while the guarded files point somewhere else.
const String kCorePath =
    'native/barechat_core/target/debug/libbarechat_core.so';

void main() {
  test('the native core is built, so the FFI-backed tests actually ran', () {
    if (Platform.environment['BARECHAT_ALLOW_NO_CORE'] == '1') {
      // Acknowledged, not hidden: say plainly what this run no longer proves.
      printOnFailure(
        'BARECHAT_ALLOW_NO_CORE=1 — native-backed tests were '
        'skipped and this run does not exercise the backend.',
      );
      return;
    }

    final file = File(kCorePath);
    expect(
      file.existsSync(),
      isTrue,
      reason:
          '\n'
          '$kCorePath is missing, so every native-backed test in this suite '
          'silently skipped and the run still reports success.\n'
          '\n'
          'Build it:\n'
          '  cargo build --manifest-path native/barechat_core/Cargo.toml\n'
          '\n'
          'In a fresh worktree you can hardlink the one from the main checkout '
          'instead of rebuilding — the Rust source is unchanged:\n'
          '  mkdir -p native/barechat_core/target/debug\n'
          '  ln /opt/barechat/$kCorePath $kCorePath\n'
          '\n'
          'If you genuinely mean to run without it, set BARECHAT_ALLOW_NO_CORE=1 '
          'and understand that a green result then says nothing about the '
          'backend, the FFI layer, or encryption.',
    );

    // Existence is not the whole claim: a zero-length or truncated file exists
    // and would still fail to dlopen at the first FFI call, which reproduces the
    // same false-green through a different door.
    expect(
      file.lengthSync(),
      greaterThan(0),
      reason:
          '$kCorePath exists but is empty — an interrupted or failed build. '
          'Rebuild it rather than trusting this run.',
    );
  });

  /// A system-wide copy silently wins over the one you just built.
  ///
  /// The generated loader's FIRST candidate is the bare name
  /// `libbarechat_core.so`, because that is how an INSTALLED build finds its
  /// library through the bundle's RUNPATH. In a developer checkout the bare
  /// name goes to the dynamic linker instead, which searches the ld.so cache —
  /// and if anyone has ever installed a copy into /usr/local/lib, that copy is
  /// what every test in this suite loads. The local build sitting in
  /// native/barechat_core/target/debug is then never opened at all.
  ///
  /// Found on 2026-08-28: /usr/local/lib held a build produced in an agent's
  /// worktree, newer than the checkout's own and exporting symbols that did not
  /// exist in this branch's source. Every `flutter test` run that day loaded it.
  /// The runs were not wrong — that library was a superset — but they were not
  /// testing this checkout's Rust code, while reporting that they were. That is
  /// the same defect as the silently-skipped native tests above: an instrument
  /// measuring something other than what it claims.
  ///
  /// This cannot detect which library dlopen actually chose — Dart's
  /// DynamicLibrary does not expose the resolved path — so it detects the
  /// CONDITION instead, which is enough: if a differing system-wide copy exists,
  /// the run is not trustworthy and says so.
  test('no system-wide libbarechat_core.so shadows the local build', () {
    if (Platform.environment['BARECHAT_ALLOW_NO_CORE'] == '1') return;

    const shadowPath = '/usr/local/lib/libbarechat_core.so';
    final shadow = File(shadowPath);
    if (!shadow.existsSync()) return;

    final local = File(kCorePath);
    if (!local.existsSync()) return; // the test above already failed for this

    // Length, not a hash: these files are ~650 MB unstripped debug builds and
    // hashing them on every suite run would cost more than the whole suite.
    // Two genuinely different builds differing in neither length nor mtime is
    // possible in principle and has not happened here; if it ever does, the
    // worst case is this check staying quiet, not a false alarm.
    final sameSize = shadow.lengthSync() == local.lengthSync();
    final shadowNewer = shadow.lastModifiedSync().isAfter(
      local.lastModifiedSync(),
    );

    expect(
      sameSize && !shadowNewer,
      isTrue,
      reason:
          '\n'
          '$shadowPath differs from this checkout\'s $kCorePath, and the loader '
          'tries the bare library name first — so the system copy is what this '
          'run actually loaded, not the one you built.\n'
          '\n'
          '  system: ${shadow.lengthSync()} bytes, ${shadow.lastModifiedSync()}\n'
          '  local:  ${local.lengthSync()} bytes, ${local.lastModifiedSync()}\n'
          '\n'
          'Remove or refresh the system copy before trusting this run:\n'
          '  rm $shadowPath   # nothing in a developer checkout needs it\n'
          '\n'
          'It exists because the loader keeps /usr/local/lib as a last-resort '
          'candidate for system installs. That fallback is fine; a STALE file '
          'there is not, because it wins over every other candidate.',
    );
  });
}
