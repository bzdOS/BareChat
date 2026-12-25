#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# Builds a deb, an rpm and an Arch package from a FAKE bundle and checks the
# package metadata (not the sources): names, versions, requirements, file
# lists. The fake bundle is a tiny ELF that NEEDs libz and the bundled
# lib/libfake.so, and libfake.so NEEDs libjvm.so (a stub that is NOT shipped),
# so rpm's automatic dependency generation, left unfiltered, would require
# libfake.so and libjvm.so.
#
# The rpm is built in both flavors (el, suse; build-rpm.sh): each must require
# exactly its own family's names from packages.yaml and none of the other
# family's names that its own table lacks (the spec's %if branch only works in
# the matching distro's container).
#
# Falsification built in: an rpm is also built from a spec with the requires
# filter lines removed, and the el-flavor rpm is checked against the SUSE
# names; the rpm assertions must FAIL on both.
#
# Needs docker (almalinux:9, archlinux:latest are pulled by build-rpm.sh /
# build-arch.sh), dpkg-deb, cc, python3 with yaml. Usage:
#   scripts/test_build_linux_packages.sh
set -euo pipefail
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY='*' PYTHONDONTWRITEBYTECODE=1

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
eval "$(python3 "$REPO_ROOT/scripts/gen_linux_packaging.py" --env --flavor el)"
DIST_EL="$PKG_RPM_DIST"
DIST_SUSE="$(python3 "$REPO_ROOT/scripts/gen_linux_packaging.py" --env --flavor suse | sed -n 's/^PKG_RPM_DIST=//p')"
FULLVER="${PKG_VERSION}-${PKG_RELEASE}"
FAILS=0
fail() { echo "FAIL: $*" >&2; FAILS=$((FAILS + 1)); }

# --- fake bundle -------------------------------------------------------------
B="$WORK/bundle"
mkdir -p "$B/lib" "$B/data" "$WORK/stub"
echo 'int jvm_stub(void){return 1;}' | cc -x c - -shared -fPIC -o "$WORK/stub/libjvm.so"
echo 'extern int jvm_stub(void); int fake_fn(void){return jvm_stub();}' |
  cc -x c - -shared -fPIC -o "$B/lib/libfake.so" -L"$WORK/stub" -Wl,--no-as-needed -ljvm
echo 'extern int fake_fn(void); extern const char *zlibVersion(void);
int main(void){return fake_fn() + (zlibVersion() == 0);}' |
  cc -x c - -o "$B/barechat" -L"$B/lib" -Wl,-rpath-link,"$WORK/stub" -Wl,--no-as-needed -lfake -l:libz.so.1 -Wl,-rpath,'$ORIGIN/lib'
echo hello > "$B/data/asset.txt"
grep -q 'NEEDED.*libjvm.so' <<<"$(readelf -d "$B/lib/libfake.so")" || { fail "fake bundle: libfake.so does not NEED libjvm.so"; }
grep -q 'NEEDED.*libfake.so' <<<"$(readelf -d "$B/barechat")" || { fail "fake bundle: barechat does not NEED libfake.so"; }

# expected requirement names for the rpm container (almalinux: %rhel is set)
python3 - "$REPO_ROOT/linux/packaging/packages.yaml" > "$WORK/expected_el.txt" <<'PY'
import sys, yaml
s = yaml.safe_load(open(sys.argv[1]))
for row in s['requires'] + [r for r in s['dlopen'] if r['need'] == 'required']:
    print('\n'.join((row.get('el', row['rpm']) or '').split()))
PY
python3 - "$REPO_ROOT/linux/packaging/packages.yaml" > "$WORK/expected_suse.txt" <<'PY'
import sys, yaml
s = yaml.safe_load(open(sys.argv[1]))
for row in s['requires'] + [r for r in s['dlopen'] if r['need'] == 'required']:
    print('\n'.join((row['suse'] or '').split()))
PY
# names only the other family requires (a flavor's rpm must not carry them)
grep -vxFf "$WORK/expected_suse.txt" "$WORK/expected_el.txt" > "$WORK/only_el.txt" || true
grep -vxFf "$WORK/expected_el.txt" "$WORK/expected_suse.txt" > "$WORK/only_suse.txt" || true
[ -s "$WORK/only_el.txt" ] && [ -s "$WORK/only_suse.txt" ] || fail "schema: el and suse name sets do not differ"
python3 - "$REPO_ROOT/linux/packaging/packages.yaml" > "$WORK/expected_arch.txt" <<'PY'
import sys, yaml
s = yaml.safe_load(open(sys.argv[1]))
for row in s['requires'] + [r for r in s['dlopen'] if r['need'] == 'required']:
    print('\n'.join((row['arch'] or '').split()))
PY
python3 - "$REPO_ROOT/linux/packaging/packages.yaml" > "$WORK/expected_deb.txt" <<'PY'
import sys, yaml
s = yaml.safe_load(open(sys.argv[1]))
for row in s['requires'] + [r for r in s['dlopen'] if r['need'] == 'required']:
    print('\n'.join(row['deb'].split()))
PY

has_line() { grep -qxF -- "$1" "$2"; }

check_files() { # <label> <list-file>  (paths with any leading ./ removed)
  local label="$1" list="$2" p
  for p in /usr/lib/barechat/barechat /usr/bin/barechat /usr/lib/barechat/lib/libfake.so /usr/lib/barechat/data/asset.txt; do
    has_line "$p" "$list" || fail "$label: file list lacks $p"
  done
  grep -q '^/usr/share/applications/.*\.desktop$' "$list" || fail "$label: no .desktop file in the file list"
  grep -q '^/usr/share/icons/hicolor/.*/apps/barechat\.png$' "$list" || fail "$label: no barechat.png icon in the file list"
}

# --- deb ---------------------------------------------------------------------
bash "$REPO_ROOT/scripts/build-deb.sh" "$B" amd64 "$FULLVER" "$WORK/out/barechat_${FULLVER}_amd64.deb" > "$WORK/deb.log" 2>&1 ||
  { cat "$WORK/deb.log" >&2; fail "build-deb.sh failed"; }
DEB="$WORK/out/barechat_${FULLVER}_amd64.deb"
echo "== dpkg-deb -I"; dpkg-deb -I "$DEB"
grep -qx " Package: ${PKG_NAME}" <<<"$(dpkg-deb -I "$DEB")" || fail "deb: Package"
grep -qx " Version: ${FULLVER}" <<<"$(dpkg-deb -I "$DEB")" || fail "deb: Version"
dpkg-deb -c "$DEB" | awk '{print $6}' | sed 's|^\./|/|; s|/$||; s|^\(/usr/bin/barechat\) -> .*|\1|' > "$WORK/deb_files.txt"
check_files deb "$WORK/deb_files.txt"
# The deb's metadata and layout are the schema's (parsed from dpkg-deb output).
read -r SCHEMA_HOMEPAGE SCHEMA_MAINTAINER SCHEMA_DESKTOP < <(python3 - "$REPO_ROOT/linux/packaging/packages.yaml" <<'PY'
import sys, yaml
s = yaml.safe_load(open(sys.argv[1]))
print(s['package']['homepage'], s['package']['maintainer'].replace(' ', '_'), s['layout']['desktop']['dest'])
PY
)
SCHEMA_MAINTAINER="${SCHEMA_MAINTAINER//_/ }"
[ "$(dpkg-deb -f "$DEB" Homepage)" = "$SCHEMA_HOMEPAGE" ] || fail "deb: Homepage is '$(dpkg-deb -f "$DEB" Homepage)', schema says '$SCHEMA_HOMEPAGE'"
[ "$(dpkg-deb -f "$DEB" Maintainer)" = "$SCHEMA_MAINTAINER" ] || fail "deb: Maintainer is '$(dpkg-deb -f "$DEB" Maintainer)', schema says '$SCHEMA_MAINTAINER'"
# Depends are the schema's deb column (+ required dlopen rows), old names, no t64.
dpkg-deb -f "$DEB" Depends | tr ',' '\n' | sed 's/^ *//' | sort -u > "$WORK/deb_depends.txt"
[ "$(sort -u "$WORK/expected_deb.txt")" = "$(cat "$WORK/deb_depends.txt")" ] || fail "deb: Depends differ from the schema deb column"
! grep -q t64 "$WORK/deb_depends.txt" || fail "deb: Depends carry a t64 name"
has_line libegl1 "$WORK/deb_depends.txt" || fail "deb: Depends lack libegl1"
has_line libgles2 "$WORK/deb_depends.txt" || fail "deb: Depends lack libgles2"
has_line ca-certificates "$WORK/deb_depends.txt" || fail "deb: Depends lack ca-certificates"
has_line "$SCHEMA_DESKTOP" "$WORK/deb_files.txt" || fail "deb: file list lacks the schema desktop path $SCHEMA_DESKTOP"

# The rpm and Arch packages are built in containers.
if ! docker info >/dev/null 2>&1; then
  if [ "$FAILS" -ne 0 ]; then echo "FAILED: $FAILS assertion(s)" >&2; exit 1; fi
  echo "SKIP: rpm and Arch packages not checked: no access to a docker daemon (deb checks passed)"
  exit 0
fi

# --- rpm ---------------------------------------------------------------------
RPM_OUT="$WORK/rpm"
RPM="$RPM_OUT/${PKG_NAME}-${FULLVER}${DIST_EL}.x86_64.rpm"
bash "$REPO_ROOT/scripts/build-rpm.sh" "$B" x86_64 "$RPM_OUT" > "$WORK/rpm.log" 2>&1 ||
  { tail -30 "$WORK/rpm.log" >&2; fail "build-rpm.sh failed"; }
rpm_q() { # <rpm-dir> <rpm-args...>
  local dir="$1"; shift
  nice -n19 ionice -c3 docker run --rm --memory 6g --network none -v "$dir:/pkg:ro" barechat-linux-pkg-rpm:1 \
    rpm "$@"
}
check_rpm() { # <rpm file> <flavor> [<expected-flavor>] ; returns 1 on any failed assertion (prints each)
  # The rpm built for <flavor> is checked against <expected-flavor>'s names
  # (default: the same; a different one is the falsification).
  local f="$1" flavor="$2" want="${3:-$2}" dir name ok=0 dist req="$WORK/rpm_req.txt"
  dir="$(dirname "$f")"; name="$(basename "$f")"
  case "$flavor" in el) dist="$DIST_EL" ;; suse) dist="$DIST_SUSE" ;; esac
  rpm_q "$dir" -qpR "/pkg/$name" | sed 's/ .*//' > "$req"
  echo "== rpm -qpR ($name)"; cat "$req"
  grep -q 'libfake\.so' "$req" && { echo "  rpm: requires libfake.so (bundled soname)" >&2; ok=1; }
  grep -q 'libjvm\.so' "$req" && { echo "  rpm: requires libjvm.so" >&2; ok=1; }
  while read -r n; do
    has_line "$n" "$req" || { echo "  rpm: schema requirement $n missing" >&2; ok=1; }
  done < "$WORK/expected_$want.txt"
  while read -r n; do
    has_line "$n" "$req" && { echo "  rpm: requires $n, a name of the other rpm family only" >&2; ok=1; }
  done < "$WORK/only_$([ "$want" = el ] && echo suse || echo el).txt"
  [ "$(rpm_q "$dir" -qp --qf '%{NAME} %{VERSION}-%{RELEASE} %{ARCH}' "/pkg/$name")" = "${PKG_NAME} ${FULLVER}${dist} x86_64" ] ||
    { echo "  rpm: name/version/arch wrong" >&2; ok=1; }
  rpm_q "$dir" -qpl "/pkg/$name" > "$WORK/rpm_files.txt"
  for p in /usr/lib/barechat/barechat /usr/bin/barechat /usr/lib/barechat/lib/libfake.so /usr/lib/barechat/data/asset.txt; do
    has_line "$p" "$WORK/rpm_files.txt" || { echo "  rpm: file list lacks $p" >&2; ok=1; }
  done
  grep -q '^/usr/share/applications/.*\.desktop$' "$WORK/rpm_files.txt" || { echo "  rpm: no .desktop" >&2; ok=1; }
  grep -q '^/usr/share/icons/hicolor/.*/apps/barechat\.png$' "$WORK/rpm_files.txt" || { echo "  rpm: no icon" >&2; ok=1; }
  return $ok
}
if check_rpm "$RPM" el; then echo "rpm el: OK"; else fail "rpm assertions on the el rpm"; fi

# --- rpm suse flavor: built in an openSUSE container, SUSE Requires ----------
bash "$REPO_ROOT/scripts/build-rpm.sh" "$B" x86_64 "$RPM_OUT" suse > "$WORK/rpm_suse.log" 2>&1 ||
  { tail -30 "$WORK/rpm_suse.log" >&2; fail "build-rpm.sh suse failed"; }
RPM_SUSE="$RPM_OUT/${PKG_NAME}-${FULLVER}${DIST_SUSE}.x86_64.rpm"
[ -f "$RPM_SUSE" ] && [ -f "$RPM" ] && [ "$RPM" != "$RPM_SUSE" ] || fail "rpm: the two flavors do not give two distinct files"
if check_rpm "$RPM_SUSE" suse; then echo "rpm suse: OK"; else fail "rpm assertions on the suse rpm"; fi
echo "== falsification: the el-flavor rpm checked against the SUSE names (assertions must fail)"
if check_rpm "$RPM" el suse 2> "$WORK/falsify_suse.err"; then
  fail "FALSIFICATION: the el rpm passed the SUSE-requires assertions"
else
  echo "falsified OK, assertions failed as they must:"; head -5 "$WORK/falsify_suse.err" | sed 's/^/  /'
fi

# --- rpm falsification: spec without the requires filter must fail -----------
python3 "$REPO_ROOT/scripts/gen_linux_packaging.py" --print barechat.spec > "$WORK/barechat.spec"
grep -v -e '^%global __requires_exclude' -e '^%global __provides_exclude' \
  "$WORK/barechat.spec" > "$WORK/nofilter.spec"
BARECHAT_PKG_SPEC="$WORK/nofilter.spec" bash "$REPO_ROOT/scripts/build-rpm.sh" "$B" x86_64 "$WORK/rpm_nofilter" > "$WORK/rpm_nofilter.log" 2>&1 ||
  { tail -30 "$WORK/rpm_nofilter.log" >&2; fail "build-rpm.sh (no-filter spec) failed"; }
echo "== falsification: rpm built from a spec WITHOUT the requires filter (assertions must fail)"
if check_rpm "$WORK/rpm_nofilter/${PKG_NAME}-${FULLVER}${DIST_EL}.x86_64.rpm" el 2> "$WORK/falsify.err"; then
  fail "FALSIFICATION: the rpm assertions passed on a spec without the filter"
else
  echo "falsified OK, assertions failed as they must:"; sed 's/^/  /' "$WORK/falsify.err"
fi

# --- Arch --------------------------------------------------------------------
ARCH_OUT="$WORK/arch"
PKG="$ARCH_OUT/${PKG_NAME}-${FULLVER}-x86_64.pkg.tar.zst"
bash "$REPO_ROOT/scripts/build-arch.sh" "$B" x86_64 "$ARCH_OUT" > "$WORK/arch.log" 2>&1 ||
  { tail -30 "$WORK/arch.log" >&2; fail "build-arch.sh failed"; }
pac() {
  nice -n19 ionice -c3 docker run --rm --memory 6g --network none -v "$ARCH_OUT:/pkg:ro" barechat-linux-pkg-arch:1 \
    pacman "$@"
}
PKGFILE="/pkg/$(basename "$PKG")"
pac -Qip "$PKGFILE" > "$WORK/pacman_info.txt"
echo "== pacman -Qip"; cat "$WORK/pacman_info.txt"
grep -qE "^Name +: ${PKG_NAME}$" "$WORK/pacman_info.txt" || fail "arch: Name"
grep -qE "^Version +: ${FULLVER}$" "$WORK/pacman_info.txt" || fail "arch: Version"
grep -qE "^Architecture +: x86_64$" "$WORK/pacman_info.txt" || fail "arch: Architecture"
DEPS_LINE="$(sed -n 's/^Depends On *: //p' "$WORK/pacman_info.txt")"
while read -r n; do
  case " $DEPS_LINE " in *" $n "*) ;; *) fail "arch: dependency $n missing";; esac
done < <(sort -u "$WORK/expected_arch.txt")
[ "$(printf '%s\n' $DEPS_LINE | sort -u | wc -l)" = "$(sort -u "$WORK/expected_arch.txt" | wc -l)" ] || fail "arch: Depends On has extra entries"
pac -Qlp "$PKGFILE" | sed 's/^barechat //' | sed 's|/$||' > "$WORK/arch_files.txt"
check_files arch "$WORK/arch_files.txt"

if [ "$FAILS" -ne 0 ]; then echo "FAILED: $FAILS assertion(s)" >&2; exit 1; fi
echo "ALL PACKAGE TESTS PASSED (deb, rpm el + suse, arch, rpm falsification)"
