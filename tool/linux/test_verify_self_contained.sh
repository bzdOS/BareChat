#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_VERIFY_SELF_CONTAINED
# purpose: verify_self_contained.sh judges only the DIRECT DT_NEEDED of the
#   bundle's own ELF files. Case A: a plugin needs only a system-base-named
#   library, which itself needs a library nobody declared: must pass. Case B: a
#   bundle .so directly needs a library that is nowhere: must fail, naming it.
#   Case D: the library is in the bundle but off the file's RUNPATH: must fail.
#   Case E: same file on the RUNPATH: must pass.
#   Case F: a .so naming the glibc loader ld-linux directly: must pass.
#   Case C: a copy of the gate with transitive (ldd) following restored must go
#   red on case A.
# intent: Prints one line per case and `TEST: OK n/n` or `TEST: FAIL ...`, exit 0/1.
# context: Offline, synthetic ELF files built with cc. The fake system-base
#   library is named like a real base entry (libsecret-1) and found through an
#   rpath, so no hook in the gate is needed. GATE=<path> tests another copy.
# END_TEST_VERIFY_SELF_CONTAINED
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
gate="${GATE:-$here/verify_self_contained.sh}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
n=0; bad=""
ok() { n=$((n + 1)); if [ "$2" = ok ]; then printf 'PASS %s\n' "$1"; else printf 'FAIL %s\n' "$1"; bad="$bad $1"; fi; }

mkdir -p "$tmp/fake"
echo 'int trans(void){return 1;}' > "$tmp/t.c"
cc -shared -fPIC -o "$tmp/fake/libundeclared.so.1" -Wl,-soname,libundeclared.so.1 "$tmp/t.c"
echo 'int trans(void); int base(void){return trans();}' > "$tmp/b.c"
cc -shared -fPIC -o "$tmp/fake/libsecret-1.so.0" -Wl,-soname,libsecret-1.so.0 "$tmp/b.c" \
  -L"$tmp/fake" -l:libundeclared.so.1 -Wl,-rpath,"$tmp/fake"
echo 'int base(void); int plug(void){return base();}' > "$tmp/p.c"
echo 'int main(void){return 0;}' > "$tmp/m.c"

mk() { mkdir -p "$1/lib"; cc -o "$1/barechat" "$tmp/m.c"; }
# A: transitive only
mk "$tmp/A"
cc -shared -fPIC -o "$tmp/A/lib/libplugin.so" "$tmp/p.c" -L"$tmp/fake" -l:libsecret-1.so.0 -Wl,-rpath,"$tmp/fake"
# B: direct, missing everywhere
mk "$tmp/B"
echo 'int trans(void); int plug(void){return trans();}' > "$tmp/pb.c"
cc -shared -fPIC -o "$tmp/B/lib/libplugin.so" "$tmp/pb.c" -L"$tmp/fake" -l:libundeclared.so.1 -Wl,-rpath,"$tmp/fake"

# D: library is in the bundle but in a directory the loader is not told about
mk "$tmp/D"; mkdir -p "$tmp/D/data"
cp "$tmp/fake/libundeclared.so.1" "$tmp/D/data/"
cc -shared -fPIC -o "$tmp/D/lib/libplugin.so" "$tmp/pb.c" -L"$tmp/fake" -l:libundeclared.so.1 -Wl,-rpath,'$ORIGIN'
# E: same, but on the RUNPATH: must pass
mk "$tmp/E"; mkdir -p "$tmp/E/data"
cp "$tmp/fake/libundeclared.so.1" "$tmp/E/data/"
cc -shared -fPIC -o "$tmp/E/lib/libplugin.so" "$tmp/pb.c" -L"$tmp/fake" -l:libundeclared.so.1 -Wl,-rpath,'$ORIGIN/../data'

# F: a bundle .so that names the glibc loader directly, as Rust cdylibs do
mk "$tmp/F"
echo 'int f(void){return 0;}' > "$tmp/f.c"
cc -shared -fPIC -o "$tmp/F/lib/libplugin.so" "$tmp/f.c" -Wl,--no-as-needed -l:ld-linux-x86-64.so.2

# Controls: the fixture has the transitive edge and no direct one in A.
if readelf -d "$tmp/A/lib/libplugin.so" | grep -q 'libundeclared'; then ok fixture-A-not-direct bad; else ok fixture-A-not-direct ok; fi
if readelf -d "$tmp/fake/libsecret-1.so.0" | grep -q 'libundeclared'; then ok fixture-edge-present ok; else ok fixture-edge-present bad; fi

out="$(bash "$gate" "$tmp/A" 2>&1)"; rc=$?
echo "$out" | grep -E 'FAIL|verify_self'
if [ $rc -eq 0 ]; then ok caseA-transitive-passes ok; else ok caseA-transitive-passes bad; fi

out="$(bash "$gate" "$tmp/B" 2>&1)"; rc=$?
echo "$out" | grep -E 'FAIL|verify_self'
if [ $rc -ne 0 ] && echo "$out" | grep -q 'needs libundeclared.so.1 '; then ok caseB-direct-missing-fails ok; else ok caseB-direct-missing-fails bad; fi

out="$(bash "$gate" "$tmp/D" 2>&1)"; rc=$?
echo "$out" | grep -E 'FAIL|verify_self'
if [ $rc -ne 0 ] && echo "$out" | grep -q 'needs libundeclared.so.1 '; then ok caseD-bundle-file-off-runpath-fails ok; else ok caseD-bundle-file-off-runpath-fails bad; fi
out="$(bash "$gate" "$tmp/E" 2>&1)"; rc=$?
echo "$out" | grep -E 'FAIL|verify_self'
if [ $rc -eq 0 ]; then ok caseE-bundle-file-on-runpath-passes ok; else ok caseE-bundle-file-on-runpath-passes bad; fi

if readelf -d "$tmp/F/lib/libplugin.so" | grep -q 'ld-linux-x86-64'; then ok fixture-F-needs-loader ok; else ok fixture-F-needs-loader bad; fi
out="$(bash "$gate" "$tmp/F" 2>&1)"; rc=$?
echo "$out" | grep -E 'FAIL|verify_self'
if [ $rc -eq 0 ]; then ok caseF-glibc-loader-passes ok; else ok caseF-glibc-loader-passes bad; fi

# C: mutation, transitive ldd following put back into a copy of the gate
if [ -z "${GATE:-}" ]; then
  mut="$here/.mut_verify_$$.sh"
  python3 - "$gate" "$mut" <<'PY'
import sys
s=open(sys.argv[1]).read()
a=s.index('check_one() { # path'); b=s.index("printf 'bundle: %s\\n'")
new='''check_one() {
  local file="$1" line resolved soname
  while read -r line; do
    resolved="$(printf '%s\\n' "$line" | awk '{for(i=1;i<=NF;i++) if($i=="=>") {print $(i+1); exit}}')"
    [ -n "$resolved" ] || continue
    case "$resolved" in "$bundle"/*) continue;; esac
    soname="$(basename "$resolved")"
    is_system_base "$soname" && continue
    report "$file" "$resolved" mutated
  done < <(LD_LIBRARY_PATH= ldd "$file" 2>/dev/null || true)
}
'''
open(sys.argv[2],'w').write(s[:a]+new+s[b:])
PY
  out="$(bash "$mut" "$tmp/A" 2>&1)"; rc=$?
  rm -f "$mut"
  echo "$out" | grep -E 'FAIL|verify_self'
  if [ $rc -ne 0 ]; then ok caseC-mutation-goes-red ok; else ok caseC-mutation-goes-red bad; fi
fi
if [ -z "$bad" ]; then printf 'TEST: OK %s/%s\n' "$n" "$n"; exit 0; fi
printf 'TEST: FAIL %s of %s:%s\n' "$(echo $bad | wc -w)" "$n" "$bad"; exit 1
