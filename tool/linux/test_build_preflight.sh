#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_BUILD_PREFLIGHT
# purpose: Offline test of build.sh's preflight: an empty environment fails with exit 3 and names
#   every missing item; a complete one passes; a delivery-less one only warns.
# intent: Never runs a build. PATH is a temp directory with symlinks to a few basics plus fake
#   tools, so the host's own patchelf/flutter cannot leak in. Falsification: BUILD_SCRIPT can point
#   at the pre-preflight build.sh (the cases must go red), and the MUTANT case at the end runs a
#   copy with the patchelf check deleted (the "only patchelf missing" case must go red).
# context: Run: bash tool/linux/test_build_preflight.sh   (BUILD_SCRIPT overrides the script).
#   Prints `TEST: OK n/n` or `TEST: FAIL k of n: names`.
# END_TEST_BUILD_PREFLIGHT
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${BUILD_SCRIPT:-$here/build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
total=0; fails=""
chk() { total=$((total+1)); [ "$2" = "$3" ] || { fails="$fails ${1// /_}"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }; }
has() { grep -qF -- "$2" "$1" && echo y || echo n; }

# basics the script itself needs, and nothing else
mkdir "$T/basic" "$T/full"
for t in dirname sha256sum cut; do ln -s "$(command -v "$t")" "$T/basic/$t"; done
for t in dirname sha256sum cut; do ln -s "$(command -v "$t")" "$T/full/$t"; done
for t in flutter cmake ninja git patchelf readelf strings ldd tar rsync; do
  printf '#!/bin/sh\nexit 0\n' > "$T/full/$t"; chmod +x "$T/full/$t"
done
printf 'onnx' > "$T/onnx.tgz"; printf 'webrtc' > "$T/webrtc.zip"
osha="$(sha256sum "$T/onnx.tgz" | cut -d' ' -f1)"; wsha="$(sha256sum "$T/webrtc.zip" | cut -d' ' -f1)"
mkdir "$T/corestore" "$T/bundles" "$T/repo"
cd "$T/repo" || exit 1   # the default core store is <cwd>/../barechat-core/store: pin it to a temp tree

run() { # PATHDIR extra-env... -> rc; stderr in $T/err, stdout in $T/out
  local pd="$1"; shift
  env -i PATH="$pd" HOME="$T" "$@" "$(command -v bash)" "$script" preflight >"$T/out" 2>"$T/err"; echo $?
}

# 1. empty environment, no tools
chk "empty env rc" "$(run "$T/basic")" 3
for n in flutter cmake ninja git patchelf readelf strings ldd tar PUB_CACHE \
         BARECHAT_ONNX_ARCHIVE BARECHAT_ONNX_SHA256 BARECHAT_WEBRTC_ARCHIVE BARECHAT_WEBRTC_SHA256 \
         BARECHAT_CORE_STORE; do
  chk "empty env names $n" "$(has "$T/err" "MISSING $n")" y
done
chk "empty env: store only warns" "$(has "$T/err" "WARN BARECHAT_BUNDLE_STORE")" y
chk "empty env: store is not an error" "$(has "$T/err" "MISSING BARECHAT_BUNDLE_STORE")" n
chk "empty env: nothing built" "$(has "$T/out" "preflight: ok")" n

full=(PUB_CACHE="$T/pub" BARECHAT_ONNX_ARCHIVE="$T/onnx.tgz" BARECHAT_ONNX_SHA256="$osha"
      BARECHAT_WEBRTC_ARCHIVE="$T/webrtc.zip" BARECHAT_WEBRTC_SHA256="$wsha" BARECHAT_CORE_STORE="$T/corestore")

# 2. everything set, no delivery store: passes, warns what is skipped
chk "complete rc" "$(run "$T/full" "${full[@]}")" 0
chk "complete says ok" "$(has "$T/out" "preflight: ok")" y
chk "complete warns about skipped delivery" "$(has "$T/err" "NOT delivered")" y
chk "complete has no MISSING" "$(has "$T/err" "MISSING")" n

# 3. with a store: no warning
chk "with store rc" "$(run "$T/full" "${full[@]}" BARECHAT_BUNDLE_STORE="$T/bundles")" 0
chk "with store no warn" "$(has "$T/err" "WARN")" n

# 4. only patchelf missing: exactly that one is reported
mkdir "$T/nopatch"; for f in "$T/full"/*; do [ "${f##*/}" = patchelf ] || ln -s "$f" "$T/nopatch/${f##*/}"; done
chk "no patchelf rc" "$(run "$T/nopatch" "${full[@]}")" 3
chk "no patchelf named" "$(has "$T/err" "MISSING patchelf")" y
chk "no patchelf only one" "$(grep -c '^  MISSING' "$T/err")" 1

# 5. wrong sha is caught, with the right value offered
chk "bad sha rc" "$(run "$T/full" "${full[@]}" BARECHAT_ONNX_SHA256="$(printf '%064d' 0)")" 3
chk "bad sha named" "$(has "$T/err" "MISSING BARECHAT_ONNX_SHA256")" y

# 6. build mode with PREFLIGHT_ONLY stops after the check
BARECHAT_LINUX_PREFLIGHT_ONLY=1 env -i PATH="$T/full" HOME="$T" "${full[@]}" BARECHAT_LINUX_PREFLIGHT_ONLY=1 \
  "$(command -v bash)" "$script" build >"$T/out" 2>"$T/err"; rc=$?
chk "build preflight-only rc" "$rc" 0
chk "build preflight-only prints ok" "$(has "$T/out" "preflight: ok")" y

# 7. MUTANT: the patchelf check removed must turn case 4 red
if [ -z "${BUILD_SCRIPT:-}" ]; then
  grep -v '^  pf_tool patchelf ' "$script" > "$here/.build_mutant.$$.sh"
  mscript="$here/.build_mutant.$$.sh"
  rc="$(env -i PATH="$T/nopatch" HOME="$T" "${full[@]}" "$(command -v bash)" "$mscript" preflight >/dev/null 2>&1; echo $?)"
  rm -f "$mscript"
  chk "mutant (no patchelf check) is caught" "$([ "$rc" = 3 ] && echo missed || echo caught)" caught
fi

if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; else echo "TEST: FAIL $(echo $fails | wc -w) of $total: $fails"; exit 1; fi
