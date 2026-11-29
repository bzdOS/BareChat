#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Prove that a Linux bundle runs on a machine that has nothing but the system
# base. The bundle is self-contained when every shared object it loads resolves
# either inside the bundle or to a library the target is expected to have.
#
#   bash tool/linux/verify_self_contained.sh [bundle-dir]
#
# bundle-dir defaults to the build recipe's own output directory. Exit 0 when
# nothing resolves outside, exit 1 with every offender named.
#
# Why this exists separately from the `verify` step in the build recipe: that one
# walks the executable and lib/*.so, and it accepts ANY path under /usr/lib. That
# is permissive enough to pass a bundle which grew a dependency on whatever
# happened to be installed on the build machine -- which is the failure this
# exists to catch. Here the system base is an explicit list, and a library that
# is not on it is reported by name.
#
# What is checked, per file:
#
#   * every .so* anywhere in the bundle, found by walking it, not by globbing
#     lib/ -- a plugin that installs its library into data/ is just as much the
#     bundle's responsibility as one that installs it into lib/;
#   * the direct DT_NEEDED entries (readelf -d) of each file, not a recursive
#     ldd: a library of the declared system base brings its own dependencies,
#     and those are not followed. A direct entry that is neither a file of the
#     bundle nor on the system base list fails, by name.

set -uo pipefail

bundle="${1:-build/linux/x64/release/bundle}"
cd "$(dirname "$0")/../.." || exit 1

if [ ! -d "$bundle" ]; then
  printf 'verify_self_contained: no such bundle dir: %s\n' "$bundle" >&2
  exit 1
fi
bundle="$(cd "$bundle" && pwd)"
bin="$bundle/barechat"

if [ ! -x "$bin" ]; then
  printf 'verify_self_contained: no barechat executable in %s\n' "$bundle" >&2
  exit 1
fi

# The system base, as exact library names: libgtk-3.so.0 is entered as
# libgtk-3, and the comparison is on the name with .so* stripped. Exact, because a
# regex over sonames is where an accidental empty alternative matches everything
# and the check silently passes -- which is worse than having no check at all.
#
# Measured, not guessed: these are the names this bundle resolved to outside
# itself, each one reviewed as belonging to a Linux desktop target -- glibc, GTK
# and its graphics stack (glibc includes its dynamic loader ld-linux, which
# Rust and C++ libraries name as a direct DT_NEEDED entry), X11/wayland, gstreamer, pulseaudio, fontconfig/freetype,
# libsecret, compression and image libraries, and the ayatana tray. libjvm is
# deliberately absent: nothing in the system base of a GTK messenger includes a
# JDK, and the bundle reaches one through libdartjni.so (reported separately).
system_base='
ld-linux-x86-64 libFLAC libX11 libX11-xcb libXau libXcomposite libXcursor libXdamage
libXdmcp libXext libXfixes libXi libXinerama libXrandr libXrender
libapparmor libasyncns libatk-1.0 libatk-bridge-2.0 libatspi
libayatana-appindicator3 libayatana-ido3-0.4 libayatana-indicator3
libblkid libbrotlicommon libbrotlidec libbsd libbz2 libc libcairo
libcairo-gobject libcap libdatrie libdbus-1 libdbusmenu-glib
libdbusmenu-gtk3 libdl libdrm libdw libelf libepoxy libexpat libffi
libfontconfig libfreetype libfribidi libgbm libgcc_s libgcrypt
libgdk-3 libgdk_pixbuf-2.0 libgio-2.0 libglib-2.0 libgmodule-2.0
libgobject-2.0 libgpg-error libgraphite2 libgstapp-1.0
libgstbase-1.0 libgstreamer-1.0 libgtk-3 libharfbuzz libjpeg liblz4
liblzma libm libmd libmount libmp3lame libmpg123 libogg libopus
libpango-1.0 libpangocairo-1.0 libpangoft2-1.0 libpcre2-8
libpixman-1 libpng16 libpthread libpulse libpulse-simple
libpulsecommon-16.1 librt libsecret-1 libselinux libsndfile
libsqlite3 libstdc++ libsystemd libthai libunwind libvorbis
libvorbisenc libwayland-client libwayland-cursor libwayland-egl
libxcb libxcb-render libxcb-shm libxkbcommon libz libzstd
'

# lib<name>.so... -> the names to compare. Two forms, because sonames are not
# consistent: libpango-1.0.so.0 carries a dotted version while libgtk-3.so.0
# carries a hyphenated one, and stripping digits blindly would turn the second
# into a name that does not exist.
soname_prefix() {
  local base
  base="$(printf '%s' "$1" | sed 's/\.so.*$//')"
  printf '%s %s\n' "$base" "$(printf '%s' "$base" | sed 's/-[0-9][0-9.]*$//')"
}

is_system_base() {
  local soname="$1" name want
  read -r -a _candidates <<< "$(soname_prefix "$soname")"
  for want in "${_candidates[@]}"; do
    [ -n "$want" ] || continue
    for name in $system_base; do
      [ "$want" = "$name" ] && return 0
    done
  done
  return 1
}

fail=0
checked=0

report() { # file, offender-path, why
  printf 'FAIL %s needs %s -- %s\n' "${1#"$bundle"/}" "$2" "$3" >&2
  fail=1
}

# Known exceptions, each with the reason it is not simply fixed here. Printed on
# every run with their count, so an exception cannot quietly become permanent.
#   "<file-suffix>|<dep-name>|<reason>"
known_exceptions='
lib/libdartjni.so|libjvm.so|nothing_in_the_bundle_links_it_and_no_Dart_code_imports_the_jni_package_that_ships_it_so_it_is_very_likely_dead_weight_but_proving_that_needs_a_running_app_which_is_not_available_here
'

is_known_exception() { # file, dep-soname -> prints reason, returns 0 when known
  local file="$1" dep="$2" entry f d reason
  for entry in $known_exceptions; do
    f="${entry%%|*}"; entry="${entry#*|}"
    d="${entry%%|*}"
    case "$entry" in *\|*) reason="${entry#*|}" ;; *) continue ;; esac
    [ "$file" = "$f" ] || continue
    [ "$dep" = "$d" ] || continue
    printf 'KNOWN %s needs %s -- %s\n' "$file" "$dep" \
      "$(printf '%s' "$reason" | tr '_' ' ')" >&2
    return 0
  done
  return 1
}

# Resolve a soname the way the loader does for a bundle file: through the
# file's own RUNPATH/RPATH entries ($ORIGIN = the file's directory), then the
# executable's. Only a hit inside the bundle counts.
in_bundle() { # file soname
  local file="$1" soname="$2" f paths dir origin
  for f in "$file" "$bin"; do
    origin="$(dirname "$f")"
    paths="$(readelf -d "$f" 2>/dev/null | sed -n 's/.*(\(RUNPATH\|RPATH\)).*\[\(.*\)\].*/\2/p' | tr '\n' ':')"
    while read -r -d ':' dir; do
      [ -n "$dir" ] || continue
      dir="${dir//\$\{ORIGIN\}/$origin}"; dir="${dir//\$ORIGIN/$origin}"
      [ -f "$dir/$soname" ] || continue
      case "$(cd "$dir" && pwd)" in "$bundle"|"$bundle"/*) return 0 ;; esac
    done <<< "$paths"
  done
  return 1
}

# Judges only the DIRECT DT_NEEDED entries of one ELF file. What a system-base
# library itself pulls in is that library's business: a build host whose gtk-3
# links extra libraries must not make the bundle fail for them.
check_one() { # path
  local file="$1" soname rel
  rel="${file#"$bundle"/}"
  while read -r soname; do
    [ -n "$soname" ] || continue
    in_bundle "$file" "$soname" && continue
    if is_known_exception "$rel" "$soname"; then
      continue
    fi
    if is_system_base "$soname"; then
      continue
    fi
    report "$file" "$soname" 'direct dependency, neither in the bundle nor in the system base this bundle declares it needs'
  done < <(readelf -d "$file" 2>/dev/null | sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\].*/\1/p')
}

printf 'bundle: %s\n' "$bundle"
check_one "$bin"; checked=$((checked + 1))
while read -r so; do
  check_one "$so"
  checked=$((checked + 1))
done < <(find "$bundle" -type f -name '*.so*' | sort)

printf 'checked: %d files (executable + every .so in the bundle)\n' "$checked"
if [ "$fail" -ne 0 ]; then
  printf 'verify_self_contained: FAIL -- the bundle needs libraries it does not carry\n' >&2
  exit 1
fi
printf 'verify_self_contained: OK -- nothing resolves outside the bundle or the system base\n'
exit 0
