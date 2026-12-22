#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# Tests scripts/release_assets.sh on a FAKE tiny bundle (same approach as
# test_build_linux_packages.sh): the deb (dpkg-deb -c), both rpms (almalinux:9
# rpm -qlp), the Arch package (archlinux tar --zstd -tf) and SHA256SUMS are
# checked. Falsification: (a) an APK carrying a string that the test's own
# pattern file matches must make the script fail (and the clean run with the
# same pattern file must pass); (b) a missing --windows-zip, a missing --apk
# and a missing --patterns file must each fail.
# Needs docker (almalinux:9, archlinux:latest, the barechat-linux-pkg-* images),
# dpkg-deb, cc, zip, python3 with yaml. Usage: scripts/test_release_assets.sh
set -euo pipefail
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY='*' PYTHONDONTWRITEBYTECODE=1
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RA="$REPO_ROOT/scripts/release_assets.sh"
BASE="${TMPDIR:-/var/tmp}/barechat-release-assets-test"
mkdir -p "$BASE"
WORK="$(mktemp -d "$BASE/t.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
eval "$(python3 "$REPO_ROOT/scripts/gen_linux_packaging.py" --env --flavor el)"
FULLVER="${PKG_VERSION}-${PKG_RELEASE}"
FAILS=0
fail() { echo "FAIL: $*" >&2; FAILS=$((FAILS + 1)); }

# --- fake inputs -------------------------------------------------------------
B="$WORK/bundle"; mkdir -p "$B/lib" "$B/data" "$WORK/stub" "$WORK/in"
echo 'int jvm_stub(void){return 1;}' | cc -x c - -shared -fPIC -o "$WORK/stub/libjvm.so"
echo 'extern int jvm_stub(void); int fake_fn(void){return jvm_stub();}' |
  cc -x c - -shared -fPIC -o "$B/lib/libfake.so" -L"$WORK/stub" -Wl,--no-as-needed -ljvm
echo 'extern int fake_fn(void); extern const char *zlibVersion(void);
int main(void){return fake_fn() + (zlibVersion() == 0);}' |
  cc -x c - -o "$B/barechat" -L"$B/lib" -Wl,-rpath-link,"$WORK/stub" -Wl,--no-as-needed -lfake -l:libz.so.1 -Wl,-rpath,'$ORIGIN/lib'
echo hello > "$B/data/asset.txt"
mkdir "$WORK/z"; echo clean > "$WORK/z/readme.txt"
( cd "$WORK/z" && zip -q "$WORK/in/BareChat-macos.zip" readme.txt && zip -q "$WORK/in/BareChat-ios-unsigned.ipa" readme.txt && zip -q "$WORK/in/app-x86_64-release.apk" readme.txt && zip -q "$WORK/in/barechat-windows-x64-$PKG_VERSION.zip" readme.txt )
cp "$WORK/in/app-x86_64-release.apk" "$WORK/in/app-arm64-v8a-release.apk"
APK1="$WORK/in/app-x86_64-release.apk"; APK2="$WORK/in/app-arm64-v8a-release.apk"
WZ="$WORK/in/barechat-windows-x64-$PKG_VERSION.zip"
echo 'SECRETMARKER[0-9]+' > "$WORK/patterns"

# --- falsification first (cheap, fail before any build) ----------------------
if bash "$RA" --version "$PKG_VERSION" --linux-bundle "$B" --apk "$APK1" --out "$WORK/o_nowin" --patterns "$WORK/patterns" >/dev/null 2>&1; then
  fail "falsification: missing --windows-zip did not fail"; else echo "ok: missing --windows-zip fails"; fi
if bash "$RA" --version "$PKG_VERSION" --linux-bundle "$B" --windows-zip "$WZ" --out "$WORK/o_noapk" --patterns "$WORK/patterns" >/dev/null 2>&1; then
  fail "falsification: missing --apk did not fail"; else echo "ok: missing --apk fails"; fi
if bash "$RA" --version "$PKG_VERSION" --linux-bundle "$B" --apk "$APK1" --windows-zip "$WZ.nope" --out "$WORK/o_badwin" --patterns "$WORK/patterns" >/dev/null 2>&1; then
  fail "falsification: nonexistent windows zip did not fail"; else echo "ok: nonexistent windows zip fails"; fi
if bash "$RA" --version "$PKG_VERSION" --linux-bundle "$B" --apk "$APK1" --windows-zip "$WZ" --out "$WORK/o_nopat" >/dev/null 2>&1; then
  fail "falsification: missing --patterns did not fail"; else echo "ok: missing --patterns fails"; fi

if bash "$RA" --version "$PKG_VERSION" --linux-bundle "$B" --apk "$APK1" --windows-zip "$WZ" --macos-zip "$WORK/in/nope.zip" --out "$WORK/o_nomac" --patterns "$WORK/patterns" >/dev/null 2>&1; then
  fail "falsification: nonexistent --macos-zip did not fail"; else echo "ok: nonexistent macos zip fails"; fi
if bash "$RA" --version "$PKG_VERSION" --linux-bundle "$B" --apk "$APK1" --windows-zip "$WZ" --ios-ipa "$WORK/in/nope.ipa" --out "$WORK/o_noipa" --patterns "$WORK/patterns" >/dev/null 2>&1; then
  fail "falsification: nonexistent --ios-ipa did not fail"; else echo "ok: nonexistent ios ipa fails"; fi

# Everything below needs release_assets.sh to build the rpm and Arch packages,
# which it does in containers.
if ! docker info >/dev/null 2>&1; then
  if [ "$FAILS" -ne 0 ]; then echo "$FAILS check(s) FAILED" >&2; exit 1; fi
  echo "SKIP: package assets, leak scan and SHA256SUMS not checked: no access to a docker daemon (argument checks passed)"
  exit 0
fi

# seeded asset: an apk member (compressed zip entry, found only via member scan)
mkdir "$WORK/seed"; head -c 3000 /dev/zero | tr '\0' 'a' > "$WORK/seed/pad.bin"; echo 'xx SECRETMARKER42 yy' > "$WORK/seed/leak.txt"
( cd "$WORK/seed" && zip -q "$WORK/in/app-leaky-release.apk" pad.bin leak.txt )
if bash "$RA" --version "$PKG_VERSION" --linux-bundle "$B" --apk "$WORK/in/app-leaky-release.apk" --windows-zip "$WZ" \
     --out "$WORK/o_leak" --patterns "$WORK/patterns" > "$WORK/leak.log" 2>&1; then
  fail "falsification: asset with a pattern match did not make the script fail"
elif grep -q 'PRIVATE TEXT' "$WORK/leak.log"; then echo "ok: seeded private text fails the script"
else fail "seeded run failed but not through the strings filter: $(tail -3 "$WORK/leak.log")"; fi

# seeded ipa: the same leak inside an --ios-ipa must be found by the member scan
( cd "$WORK/seed" && zip -q "$WORK/in/Leaky.ipa" pad.bin leak.txt )
if bash "$RA" --version "$PKG_VERSION" --linux-bundle "$B" --apk "$APK1" --windows-zip "$WZ" --ios-ipa "$WORK/in/Leaky.ipa" \
     --out "$WORK/o_leakipa" --patterns "$WORK/patterns" > "$WORK/leakipa.log" 2>&1; then
  fail "falsification: ipa with a pattern match did not make the script fail"
elif grep -q 'members of Leaky-' "$WORK/leakipa.log"; then echo "ok: seeded private text in an ipa fails the script"
else fail "ipa leak run failed but not through the member scan: $(tail -3 "$WORK/leakipa.log")"; fi

# --- the real (fake-bundle) run ----------------------------------------------
O="$WORK/out"
bash "$RA" --version "$PKG_VERSION" --linux-bundle "$B" --apk "$APK1" --apk "$APK2" --windows-zip "$WZ" \
  --macos-zip "$WORK/in/BareChat-macos.zip" --ios-ipa "$WORK/in/BareChat-ios-unsigned.ipa" --out "$O" --patterns "$WORK/patterns" > "$WORK/run.log" 2>&1 || { tail -30 "$WORK/run.log" >&2; fail "release_assets.sh failed on clean input (also proves the clean run passes the same pattern file)"; }

DEB="$O/barechat_${FULLVER}_amd64.deb"
RPM_EL="$(ls "$O"/barechat-*.el9.x86_64.rpm 2>/dev/null | head -1 || true)"
RPM_SUSE="$(ls "$O"/barechat-*.suse.x86_64.rpm 2>/dev/null | head -1 || true)"
ARCHPKG="$(ls "$O"/barechat-*-x86_64.pkg.tar.zst 2>/dev/null | head -1 || true)"
for f in "$DEB" "$RPM_EL" "$RPM_SUSE" "$ARCHPKG" "$O/SHA256SUMS" "$O/app-x86_64-release-$PKG_VERSION.apk" "$O/app-arm64-v8a-release-$PKG_VERSION.apk" "$O/barechat-windows-x64-$PKG_VERSION.zip" "$O/BareChat-macos-$PKG_VERSION.zip" "$O/BareChat-ios-unsigned-$PKG_VERSION.ipa"; do
  [ -s "$f" ] || fail "missing asset: $f"
done
ls "$O" | grep -qi appimage && fail "an AppImage was produced"

want() { grep -qE "$1" "$2" || fail "$3: no match for $1"; }
dpkg-deb -c "$DEB" > "$WORK/deb.lst"
for p in '/usr/lib/barechat/barechat' '/usr/bin/barechat' '/usr/lib/barechat/lib/libfake.so' '/usr/lib/barechat/data/asset.txt' '/usr/share/applications/.*\.desktop' '/usr/share/icons/hicolor/.*/apps/barechat\.png'; do want "$p" "$WORK/deb.lst" deb; done
for r in "$RPM_EL" "$RPM_SUSE"; do
  [ -n "$r" ] || continue
  docker run --rm -v "$r:/p.rpm:ro" almalinux:9 rpm -qlp /p.rpm > "$WORK/rpm.lst" 2>&1 || fail "rpm -qlp $r"
  for p in '^/usr/lib/barechat/barechat$' '^/usr/bin/barechat$' '^/usr/lib/barechat/lib/libfake\.so$' '^/usr/lib/barechat/data/asset\.txt$' '\.desktop$' 'barechat\.png$'; do want "$p" "$WORK/rpm.lst" "rpm $(basename "$r")"; done
done
docker run --rm -v "$ARCHPKG:/p.pkg.tar.zst:ro" archlinux:latest tar --zstd -tf /p.pkg.tar.zst > "$WORK/arch.lst" 2>&1 || fail "arch tar -tf"
for p in 'usr/lib/barechat/barechat$' 'usr/bin/barechat$' 'usr/lib/barechat/lib/libfake\.so$' 'usr/lib/barechat/data/asset\.txt$' '\.desktop$' 'barechat\.png$'; do want "$p" "$WORK/arch.lst" arch; done

# SHA256SUMS: verifies, and lists exactly the assets (no more, no fewer)
( cd "$O" && sha256sum -c --quiet SHA256SUMS ) || fail "SHA256SUMS does not verify"
[ "$(wc -l < "$O/SHA256SUMS")" -eq 9 ] || fail "SHA256SUMS lists $(wc -l < "$O/SHA256SUMS") files, expected 9"
( cd "$O" && ls | grep -v '^SHA256SUMS$' | sort ) > "$WORK/have.txt"
awk '{print $2}' "$O/SHA256SUMS" | sort > "$WORK/listed.txt"
cmp -s "$WORK/have.txt" "$WORK/listed.txt" || fail "SHA256SUMS entries differ from the files in the out dir"
# falsify the checksum check: corrupting an asset must break verification
cp -r "$O" "$WORK/out_bad"; echo x >> "$WORK/out_bad/$(basename "$WZ")"
( cd "$WORK/out_bad" && sha256sum -c --quiet SHA256SUMS >/dev/null 2>&1 ) && fail "falsification: corrupted asset still verifies"

if [ "$FAILS" -ne 0 ]; then echo "$FAILS check(s) FAILED" >&2; exit 1; fi
echo "test_release_assets: all checks passed"
