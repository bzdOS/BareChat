#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# Tests scripts/release_packages.sh and scripts/make-android-release-key.sh with
# fake autobuild artifacts, a throwaway git repo, a fake apksigner/zipalign on
# PATH and a fake release_assets.sh (no docker, no build). Checks: the good run
# hands SIGNED apks to release_assets and writes MANIFEST.txt; a sha off the trunk, a red or absent autobuild verdict,
# a build number not above an earlier tag,
# a wrong pubspec version, a missing artifact (named), a check-mode apk, a missing
# key env/file and a Debug certificate each fail; the key password never shows in
# any argv or environment the fakes recorded; --unsigned needs no key and marks
# the set as not for publishing; the key script refuses to overwrite.
# Usage: scripts/test_release_packages.sh [driver]   (driver: for the falsification run)
set -euo pipefail
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY='*' PYTHONDONTWRITEBYTECODE=1
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RP="${1:-$REPO_ROOT/scripts/release_packages.sh}"
KEYSCRIPT="$REPO_ROOT/scripts/make-android-release-key.sh"
BASE="${TMPDIR:-/var/tmp}/barechat-release-packages-test"
mkdir -p "$BASE"
WORK="$(mktemp -d "$BASE/t.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
FAILS=0
fail() { echo "FAIL: $*" >&2; FAILS=$((FAILS + 1)); }
PW='Zq7Rw-secret-pass-9xK'

# --- git fixture: trunk (0.6.0), a side commit off it, a 0.7.0 commit ----------
G="$WORK/repo"; mkdir -p "$G"
git -C "$G" init -q -b integration/trunk
git -C "$G" config user.email t@example.invalid; git -C "$G" config user.name t
printf 'name: x\nversion: 0.6.0+2\n' > "$G/pubspec.yaml"; git -C "$G" add -A; git -C "$G" commit -q -m one
S_OK="$(git -C "$G" rev-parse HEAD)"
git -C "$G" checkout -q -b side
echo s > "$G/side"; git -C "$G" add -A; git -C "$G" commit -q -m side
S_SIDE="$(git -C "$G" rev-parse HEAD)"
git -C "$G" checkout -q integration/trunk
printf 'name: x\nversion: 0.7.0+1\n' > "$G/pubspec.yaml"; git -C "$G" commit -q -am seven
S_V7="$(git -C "$G" rev-parse HEAD)"

# --- autobuild state fixture ---------------------------------------------------
ST="$WORK/state"
mkapk() { # file abi [lib-to-leave-out]: a zip shaped like the APK, the Rust core and the Dart snapshot of its ABI
  python3 -I - "$1" "$2" "${3:-}" <<'PY'
import sys, zipfile
path, abi, skip = sys.argv[1:4]
with zipfile.ZipFile(path, "w") as z:
    z.writestr("AndroidManifest.xml", "x")
    for lib in ("libbarechat_core.so", "libapp.so"):
        if lib != skip:
            z.writestr("lib/%s/%s" % (abi, lib), "x")
PY
}
mkrun() { # sha -> run dir with every artifact
  local d="$ST/run-${1:0:12}"; mkdir -p "$d/linux-bundle" "$d/windows/release"
  printf '#!/bin/sh\n' > "$d/linux-bundle/barechat"; chmod +x "$d/linux-bundle/barechat"
  for abi in armeabi-v7a arm64-v8a x86_64; do
    mkapk "$d/app-$abi-release.apk" "$abi"; echo tag > "$d/app-$abi-release.apk.mode"
  done
  echo zip > "$d/windows/release/barechat-windows-x64-0.6.0.zip"
  echo "$1" > "$d/SHA"
  printf '%s OK step=-\n' ANDROID LINUX WINDOWS HEADLESS > "$d/verdict3"
}
mkrun "$S_OK"; mkrun "$S_SIDE"; mkrun "$S_V7"

# --- fakes ---------------------------------------------------------------------
FB="$WORK/fakebin"; mkdir -p "$FB"
LOG="$WORK/calls.log"; : > "$LOG"
cat > "$FB/zipalign" <<FEOF
#!/bin/bash
echo "zipalign \$*" >> "$LOG"; env >> "$LOG"
n=\$#; cp "\${@:\$((n-1)):1}" "\${@:\$n:1}"
FEOF
cat > "$FB/apksigner" <<FEOF
#!/bin/bash
echo "apksigner \$*" >> "$LOG"; env >> "$LOG"
if [ "\$1" = sign ]; then
  # like the real apksigner: every file:<path> is read as the NEXT line of one stream per path
  # (a one-line file serves the first option, the second hits EOF)
  declare -A used
  prev=""
  for a in "\$@"; do
    case "\$prev" in --ks-pass|--key-pass)
      f="\${a#file:}"; used[\$f]=\$(( \${used[\$f]:-0} + 1 ))
      [ "\$(grep -c "" "\$f")" -ge "\${used[\$f]}" ] || { echo "Failed to read \$prev: end of file" >&2; exit 3; } ;;
    esac
    prev="\$a"
  done
  out=""; prev=""; for a in "\$@"; do [ "\$prev" = --out ] && out="\$a"; prev="\$a"; done
  cp "\${@: -1}" "\$out"; echo SIGNED >> "\$out"
else
  echo "Signer #1 certificate DN: \${FAKE_CERT_DN:-CN=BareChat}"
fi
FEOF
cat > "$FB/objdump" <<'FEOF'
#!/bin/bash
exit 0
FEOF
chmod +x "$FB"/*
RA_FAKE="$WORK/fake_release_assets.sh"
cat > "$RA_FAKE" <<FEOF
#!/bin/bash
echo "release_assets \$*" >> "$LOG"
out=""; prev=""
for a in "\$@"; do
  case "\$prev" in --out) out="\$a" ;; --apk) [[ "\$a" == *-unsigned.apk ]] || grep -q SIGNED "\$a" || { echo "UNSIGNED apk passed: \$a" >&2; exit 9; }; cp "\$a" "\$out/\$(basename "\$a")" 2>/dev/null || true ;; esac
  prev="\$a"
done
mkdir -p "\$out"; for a in "\$@"; do case "\$a" in *.apk) cp "\$a" "\$out/\$(basename "\$a")" ;; esac; done
( cd "\$out" && sha256sum -- *.apk > SHA256SUMS )
FEOF
chmod +x "$RA_FAKE"
PATS="$WORK/patterns.txt"; echo 'NEVER-PRESENT-PATTERN' > "$PATS"
KEYDIR="$WORK/key"; mkdir -p "$KEYDIR"; echo fakejks > "$KEYDIR/release.jks"; printf '%s' "$PW" > "$KEYDIR/keypass"

run() { # name expected(0|1) pattern-in-output -- args... ; env via exported vars
  local name="$1" want="$2" pat="$3"; shift 3
  local rc=0 PATARGS=(--patterns "$PATS")
  [ -z "${NOPAT:-}" ] || PATARGS=()
  env PATH="$FB:$PATH" BARECHAT_REPO="$G" BARECHAT_AUTOBUILD_STATE="$ST" RELEASE_ASSETS_SH="$RA_FAKE" \
      BARECHAT_OBJDUMP="$FB/objdump" \
      BARECHAT_ANDROID_KEYSTORE="${KS-$KEYDIR/release.jks}" BARECHAT_ANDROID_KEYPASS_FILE="${KPF-$KEYDIR/keypass}" \
      bash "$RP" "$@" "${PATARGS[@]}" > "$WORK/$name.log" 2>&1 || rc=$?
  if [ "$want" = 0 ] && [ "$rc" -ne 0 ]; then fail "$name: expected success, rc=$rc: $(tail -3 "$WORK/$name.log")"; return; fi
  if [ "$want" = 1 ] && [ "$rc" -eq 0 ]; then fail "$name: expected failure, got success"; return; fi
  if [ -n "$pat" ] && ! grep -q -- "$pat" "$WORK/$name.log"; then fail "$name: output lacks '$pat': $(tail -3 "$WORK/$name.log")"; return; fi
  echo "ok: $name"
}

OUT1="$WORK/out1"
: > "$LOG"
run good 0 "release_packages: OK" --version 0.6.0 --sha "$S_OK" --out "$OUT1"
[ -s "$OUT1/MANIFEST.txt" ] && grep -q "sha: $S_OK" "$OUT1/MANIFEST.txt" || fail "good: MANIFEST.txt lacks the sha"
[ -s "$OUT1/SHA256SUMS" ] || fail "good: no SHA256SUMS"
grep -c 'apk' "$OUT1/SHA256SUMS" | grep -q '^3$' || fail "good: expected 3 apks in SHA256SUMS"
grep -q '^zipalign -f -p 4 ' "$LOG" || fail "good: zipalign not called"
grep -q 'apksigner verify --print-certs' "$LOG" || fail "good: verify --print-certs not called"
grep -q -- '--ks-pass file:' "$LOG" && grep -q -- '--key-pass file:' "$LOG" || fail "good: password not passed as file:<path>"
grep -q -- 'release_assets .*--patterns '"$PATS" "$LOG" || fail "good: --patterns not passed to release_assets"
ls "$OUT1"/.rp.* >/dev/null 2>&1 && fail "good: password copies left behind in the work dir"
if grep -q -- "$PW" "$LOG"; then fail "the key password appears in an argv or an environment recorded by the fakes"; else echo "ok: password absent from argv and environment"; fi
# the run with mac and ios inputs passes them on
echo m > "$WORK/m.zip"; echo i > "$WORK/i.ipa"; : > "$LOG"
run extras 0 "" --version 0.6.0 --sha "$S_OK" --out "$WORK/out2" --macos-zip "$WORK/m.zip" --ios-ipa "$WORK/i.ipa"
grep -q 'release_assets .*--macos-zip .*m.zip .*--ios-ipa .*i.ipa' "$LOG" || fail "extras: mac/ios not passed to release_assets"
run no_mac_file 1 "macOS zip missing" --version 0.6.0 --sha "$S_OK" --out "$WORK/o3" --macos-zip "$WORK/none.zip"

NOPAT=1 run no_patterns 1 "--patterns is required" --version 0.6.0 --sha "$S_OK" --out "$WORK/o3b"
[ ! -e "$WORK/o3b/SHA256SUMS" ] || fail "no_patterns: assets were produced without a filter"
run sha_off_trunk 1 "not an ancestor of refs/heads/integration/trunk" --version 0.6.0 --sha "$S_SIDE" --out "$WORK/o4"
run wrong_version 1 "not 0.6.0" --version 0.6.0 --sha "$S_V7" --out "$WORK/o5"
run unknown_sha 1 "not a commit" --version 0.6.0 --sha deadbeefdeadbeefdeadbeef --out "$WORK/o6"

# the build number must be above that of every other release tag
git -C "$G" tag v0.5.9 "$S_OK" # +2, the same number as the sha being released
run build_number_not_above 1 "build number +2 is not above +2 of v0.5.9" --version 0.6.0 --sha "$S_OK" --out "$WORK/o6a"
git -C "$G" tag -d v0.5.9 >/dev/null
git -C "$G" tag v0.6.0 "$S_OK" # the release's own tag is no floor: a rerun after tagging
run own_tag 0 "release_packages: OK" --version 0.6.0 --sha "$S_OK" --out "$WORK/o6d"
git -C "$G" tag -d v0.6.0 >/dev/null

# the autobuild verdict of the sha decides
V="$ST/run-${S_OK:0:12}/verdict3"; cp "$V" "$V.green"
sed -i 's/^ANDROID OK /ANDROID FAIL /' "$V"
run red_verdict 1 "not green" --version 0.6.0 --sha "$S_OK" --out "$WORK/o6b"
rm "$V"
run no_verdict 1 "no verdict3" --version 0.6.0 --sha "$S_OK" --out "$WORK/o6c"
mv "$V.green" "$V"

# rehearsal: no key, no verdict, a check-mode APK, two ABIs; the set says it is not for publishing
RU="$ST/run-${S_OK:0:12}"
mv "$RU/verdict3" "$RU/verdict3.gone"; mv "$RU/app-armeabi-v7a-release.apk" "$RU/v7a.gone"
echo check > "$RU/app-x86_64-release.apk.mode"; : > "$LOG"
KS="" KPF="" run unsigned 0 "release_packages: OK" --version 0.6.0 --sha "$S_OK" --out "$WORK/ou" --unsigned
grep -q '^REHEARSAL, NOT FOR PUBLISHING' "$WORK/ou/MANIFEST.txt" || fail "unsigned: MANIFEST.txt does not say it is a rehearsal"
grep -q 'app-arm64-v8a-unsigned.apk' "$WORK/ou/SHA256SUMS" || fail "unsigned: APK name does not say unsigned"
grep -q 'release\.apk' "$WORK/ou/SHA256SUMS" && fail "unsigned: an APK carries a release name"
grep -q '^apksigner' "$LOG" && fail "unsigned: apksigner was called"
mv "$RU/verdict3.gone" "$RU/verdict3"; mv "$RU/v7a.gone" "$RU/app-armeabi-v7a-release.apk"
echo tag > "$RU/app-x86_64-release.apk.mode"

# missing artifacts, each named
for what in "linux-bundle/barechat:Linux bundle missing" "app-arm64-v8a-release.apk:release APK missing" "windows/release/barechat-windows-x64-0.6.0.zip:Windows zip missing"; do
  f="${what%%:*}"; msg="${what#*:}"
  mv "$ST/run-${S_OK:0:12}/$f" "$ST/run-${S_OK:0:12}/$f.gone"
  run "missing_${f//\//_}" 1 "$msg" --version 0.6.0 --sha "$S_OK" --out "$WORK/o7"
  grep -q "$(basename "$f")\|$(dirname "$f")" "$WORK/missing_${f//\//_}.log" || fail "missing $f: the message does not name the file"
  mv "$ST/run-${S_OK:0:12}/$f.gone" "$ST/run-${S_OK:0:12}/$f"
done
echo check > "$ST/run-${S_OK:0:12}/app-x86_64-release.apk.mode"
run check_mode_apk 1 "not tag" --version 0.6.0 --sha "$S_OK" --out "$WORK/o8"
echo tag > "$ST/run-${S_OK:0:12}/app-x86_64-release.apk.mode"
# an APK the build called "Built" but without the Dart snapshot or the Rust core never reaches signing
# (12.12: the arm64 and x86_64 APKs of the tag run of 29de3697 had no libapp.so and died at start)
for what in "libapp.so:lib/arm64-v8a/libapp.so" "libbarechat_core.so:lib/arm64-v8a/libbarechat_core.so"; do
  lib="${what%%:*}"; entry="${what#*:}"
  mkapk "$ST/run-${S_OK:0:12}/app-arm64-v8a-release.apk" arm64-v8a "$lib"; : > "$LOG"
  run "apk_without_$lib" 1 "MISSING .*$entry" --version 0.6.0 --sha "$S_OK" --out "$WORK/o8-$lib"
  [ ! -e "$WORK/o8-$lib/SHA256SUMS" ] || fail "apk_without_$lib: assets were produced from an unstartable APK"
  grep -q '^apksigner sign' "$LOG" && fail "apk_without_$lib: an APK without $lib reached signing"
  mkapk "$ST/run-${S_OK:0:12}/app-arm64-v8a-release.apk" arm64-v8a
done

# key handling
KS="" run no_ks_env 1 "BARECHAT_ANDROID_KEYSTORE is not set" --version 0.6.0 --sha "$S_OK" --out "$WORK/o9"
KPF="" run no_kp_env 1 "BARECHAT_ANDROID_KEYPASS_FILE is not set" --version 0.6.0 --sha "$S_OK" --out "$WORK/o10"
KS="$WORK/nope.jks" run no_ks_file 1 "keystore not found" --version 0.6.0 --sha "$S_OK" --out "$WORK/o11"
KPF="$WORK/nope" run no_kp_file 1 "password file missing" --version 0.6.0 --sha "$S_OK" --out "$WORK/o12"
FAKE_CERT_DN="CN=Android Debug, O=Android, C=US" run debug_cert 1 "Android Debug" --version 0.6.0 --sha "$S_OK" --out "$WORK/o13"
export FAKE_CERT_DN="CN=Android Debug, O=Android, C=US"; run debug_cert_env 1 "Android Debug" --version 0.6.0 --sha "$S_OK" --out "$WORK/o14"; unset FAKE_CERT_DN

# --- key script ------------------------------------------------------------------
if command -v keytool >/dev/null; then
  KD="$WORK/newkey"
  bash "$KEYSCRIPT" "$KD" > "$WORK/key.log" 2>&1 || fail "key script failed: $(tail -3 "$WORK/key.log")"
  [ "$(stat -c %a "$KD/release.jks")" = 600 ] && [ "$(stat -c %a "$KD/keypass")" = 600 ] || fail "key files are not mode 600"
  if grep -q -- "$(cat "$KD/keypass")" "$WORK/key.log"; then fail "the key script printed the password"; else echo "ok: key script does not print the password"; fi
  keytool -list -keystore "$KD/release.jks" -storepass:file "$KD/keypass" 2>&1 | grep -q 'barechat' || fail "keystore has no alias barechat"
  keytool -list -v -keystore "$KD/release.jks" -storepass:file "$KD/keypass" 2>&1 | grep -q 'CN=BareChat' || fail "keystore DN is not CN=BareChat"
  if bash "$KEYSCRIPT" "$KD" >/dev/null 2>&1; then fail "key script overwrote an existing key"; else echo "ok: key script refuses to overwrite"; fi
else
  fail "keytool not available, key script not tested"
fi

if [ "$FAILS" -ne 0 ]; then echo "$FAILS check(s) FAILED" >&2; exit 1; fi
echo "test_release_packages: all checks passed"
