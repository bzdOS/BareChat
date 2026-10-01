#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Rewrites cargokit's precompiled-binary fetch to read a vendored pair offline.

Applied to the build_tool copy inside each staged cargokit directory (see the
`barechat` module's build-commands in flatpak/im.barechat.BareChat.yml).

WHY A PATCH AND NOT A CACHE DIRECTORY
-------------------------------------
cargokit caches a downloaded prebuilt library at

    <targetTempDir>/precompiled/<crateHash>/<fileName>

and only downloads when that file is absent:

    if (!File(downloadedPath).existsSync()) { await _tryDownloadArtifacts(...); }

So pre-staging the pair into that directory would make the build succeed
WITHOUT ever calling `_tryDownloadArtifacts`, and therefore without ever
running the ed25519 signature check on the bytes it is about to link
against:

    if (verify(publicKey, res.bodyBytes, signature.bodyBytes)) { ...write... }

That is exactly the silent substitution this must not be: a vendored
library that does not match the plugin's published signature would be
linked in unverified. So this patch leaves the verification path intact
and only replaces the *transport*: the two `_get` calls become reads of
the vendored files, and the response they synthesise feeds the unchanged
`verify(...)` call. The signature still gates the artifact, and a mismatch
still lands in the existing `_log.shout('Signature verification failed!')`
branch rather than being written to disk.

Because the URL still carries the crate hash, the vendored file is only
ever used for the crate hash it was published under: a plugin update that
changes the hash asks for a URL this responder does not have a file for,
gets the 404 branch, and the build fails loudly instead of silently
falling back to some other build of the library.

ENVIRONMENT
-----------
  CARGOKIT_OFFLINE_PRECOMPILED_DIR
      Directory holding the vendored pair. Files are looked up by the URL's
      basename. Unset or empty leaves `_get` untouched.
"""

import os
import sys

MARKER = "CARGOKIT_OFFLINE_PRECOMPILED_DIR"

# Anchored on the real upstream body of `_get`, so an upstream change to that
# method makes this refuse to patch instead of silently producing a file
# whose offline branch was never inserted.
ORIGINAL = """  static Future<Response> _get(Uri url, {Map<String, String>? headers}) async {
    int attempt = 0;"""

REPLACEMENT = r"""  static Future<Response> _get(Uri url, {Map<String, String>? headers}) async {
    // Offline prebuilt artifacts: serve the vendored pair from disk instead
    // of the network. This only replaces the transport -- the caller's
    // verify(...) on these bytes is unchanged, so a vendored library that
    // does not match the published signature is still rejected.
    final offlineDir = Platform.environment['%(marker)s'];
    if (offlineDir != null && offlineDir.isNotEmpty) {
      final name = path.basename(url.path);
      final candidate = File(path.join(offlineDir, name));
      if (candidate.existsSync()) {
        _log.info('Using vendored precompiled artifact $name from $offlineDir');
        return Response.bytes(candidate.readAsBytesSync(), 200);
      }
      _log.severe(
          'No vendored precompiled artifact named $name in $offlineDir '
          '(requested $url). Refusing to reach the network.');
      return Response.bytes(const [], 404);
    }
    int attempt = 0;""" % {"marker": MARKER}


def main() -> int:
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} <artifacts_provider.dart>", file=sys.stderr)
        return 2

    path = sys.argv[1]
    with open(path, "r", encoding="utf-8") as handle:
        source = handle.read()

    if MARKER in source:
        print(f"already patched: {path}")
        return 0

    if source.count(ORIGINAL) != 1:
        print(
            f"{path}: expected exactly one unpatched _get definition, "
            f"found {source.count(ORIGINAL)}",
            file=sys.stderr,
        )
        return 1

    patched = source.replace(ORIGINAL, REPLACEMENT)

    with open(path, "w", encoding="utf-8") as handle:
        handle.write(patched)

    print(f"patched offline precompiled fetch: {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())