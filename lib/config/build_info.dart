// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Build provenance: which source revision produced the binary that is
/// actually running.
///
/// Why this exists (2026-08-25): an Android device-verification pass spent a
/// long stretch debugging a *stale* APK — an older build that predated
/// several merges — and the staleness was noticed only by eye, from outdated
/// on-screen copy. Nothing in the app could answer "is the binary on this
/// device the one I just built?", so a real-looking bug report was produced
/// against code that was not running.
///
/// [kBuildId] is injected at build time:
///
/// ```sh
/// flutter build apk --debug $(python3 scripts/devctl.py build-args)
/// ```
///
/// which expands to `--dart-define=BARECHAT_BUILD_ID=<short-sha>[+dirty] <iso8601>`.
/// A build made without that flag reports `unknown`, which is itself the
/// useful answer ("this binary has no provenance, don't trust a device
/// result from it").
library;

import 'package:flutter/foundation.dart' show kDebugMode;

///
/// Deliberately a `const` from `String.fromEnvironment` rather than a runtime
/// lookup: it is baked into the binary, so it cannot drift from the code it
/// was compiled alongside the way a file read at runtime could.
const String kBuildId = String.fromEnvironment(
  'BARECHAT_BUILD_ID',
  defaultValue: 'unknown',
);

/// True when this binary carries no build stamp — see [kBuildId].
bool get kBuildIdIsUnknown => kBuildId == 'unknown';

/// `BARECHAT_INSPECT` build flag (off by default).
///
/// When `true`, the in-app introspection surface
/// ([DevCtl]/[DevVmService.start] and the semantics tree) is enabled in
/// builds that are otherwise [kReleaseMode] — so automated testers can run
/// against a release-shape binary (real optimisation passes, no debug-only
/// console) and still address the UI by widget identity, dump state on
/// demand, and drive the app through semantics actions instead of
/// coordinate clicks. See `scripts/devctl.py` and the in-app build flag in
/// `lib/barechat/features/dev_diagnostics.dart` for the full picture.
///
/// This flag does NOTHING on its own. The build that flips it must also
/// disable Flutter's tree-shake-icons optimisation, otherwise release builds
/// will strip the Material icons a semantics dump relies on for node
/// identity (set `--no-tree-shake-icons` in addition to this define, or
/// pass `--dart-define-from-file=config/inspect.json`). Default `false`
/// keeps production builds unchanged: DevCtl/DevVmService are inert,
/// semantics are not force-enabled.
const bool kInspectMode = bool.fromEnvironment(
  'BARECHAT_INSPECT',
  defaultValue: false,
);

/// True whenever the in-app introspection surface should be active:
///
/// * `kDebugMode` — local debug builds (the developer running `flutter run`).
/// * `kInspectMode` — release builds explicitly compiled for automation
///   (`--dart-define=BARECHAT_INSPECT=true`), e.g. the desktop testers'
///   pre-baked artifacts.
bool get kIntrospectionActive => kDebugMode || kInspectMode;
