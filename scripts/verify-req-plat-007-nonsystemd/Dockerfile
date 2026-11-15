# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# REQ-PLAT-007 non-systemd/OpenRC verification container.
#
# Purpose: get a real, reproducible answer for the audit gap in
# requirements/audit/platform.xml's REQ-PLAT-007 ("No evidence either way was
# found for OpenRC/non-systemd startup"), instead of leaving it open forever.
#
# Why Devuan, not Alpine: Alpine uses musl libc, which is ABI-incompatible
# with this app's actual prebuilt `flutter build linux --debug` binary (glibc-
# linked; would need a from-scratch musl rebuild, a libc concern, not an
# init-system one). Devuan is Debian with every systemd dependency removed
# from the base system and OpenRC/sysvinit/runit offered as pure
# alternatives -- no systemd binary, unit file, or PID-1 dependency anywhere
# in a Devuan install. `excalibur` (Devuan 6, Debian trixie base) was picked
# over the older `daedalus`/`chimaera` releases specifically because its
# glibc (2.41) is new enough to satisfy the GLIBC_2.38 symbol version this
# app's flutter_secure_storage_linux_plugin.so was linked against (verified
# via `objdump -T`) -- daedalus's glibc 2.36 is not.
#
# Build (from the repo root):
#   docker build -f scripts/verify-req-plat-007-nonsystemd/Dockerfile \
#     -t barechat-nonsystemd-verify \
#     --build-context bundle=build/linux/x64/debug/bundle \
#     --build-context nativecore=native/barechat_core/target/debug \
#     .
# (see run.sh in this directory for the exact commands actually used, since
# older Docker CLIs may not support --build-context; run.sh stages a plain
# build directory instead, which works on any Docker version.)

FROM devuan/devuan:excalibur

RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      openrc \
      dbus dbus-x11 \
      libgtk-3-0t64 \
      libayatana-appindicator3-1 \
      libsecret-1-0 gnome-keyring \
      libgstreamer1.0-0 libgstreamer-plugins-base1.0-0 \
      libpulse0 \
      libegl1 libgles2 libgl1 \
      xvfb x11-utils x11-apps \
      ca-certificates procps psmisc \
    && rm -rf /var/lib/apt/lists/*

# Prove there is no systemd *init system* anywhere in this image -- fail the
# build loudly if there is, rather than silently testing something other
# than what this is meant to test.
#
# Note the distinction this check makes on purpose: `libsystemd0` (the sd-bus/
# sd-journal/sd-login *client library*, pulled in transitively here by
# dbus/libpulse0, both of which link it optionally for systemd-integration
# features -- verified separately via `ldd`/`objdump` on the actual app
# binary) is expected and harmless; it is not the `systemd` package (the
# init system / PID 1 / unit-file machinery itself), which is what this
# check actually forbids. `sd_booted()` (glibc/libsystemd's own standard
# "is systemd actually running" check, used by real-world software such as
# libpulse's systemd-journal logger) looks for /run/systemd/system, not for
# whether libsystemd0 is merely installed -- so that is what gets asserted
# absent below, alongside the systemd/systemd-sysv packages and systemctl.
RUN if dpkg -l | grep -qiE '^ii\s+(systemd|systemd-sysv|systemd-.*)\s'; then echo "FAIL: systemd init package present" >&2; dpkg -l | grep -i systemd >&2; exit 1; fi \
    && if [ -x /bin/systemctl ] || [ -x /usr/bin/systemctl ]; then echo "FAIL: systemctl present" >&2; exit 1; fi \
    && if [ -d /run/systemd/system ]; then echo "FAIL: /run/systemd/system present" >&2; exit 1; fi \
    && echo "Confirmed: no systemd init package, no systemctl, no /run/systemd/system in this image (libsystemd0 client library, if present, is a separate, non-init-system thing -- see this RUN step's comment)." \
    && dpkg -l | grep -i systemd || echo "(no systemd-named packages at all)"

WORKDIR /usr/local/share/bc-linux-test
COPY bundle/ ./bundle/
# lib/barechat/backend/rust_sdk_backend.dart's _tryLoadLibrary() tries, in
# order: a bare 'libbarechat_core.so' (resolved via the dynamic linker's
# normal search path), 'native/barechat_core/target/debug/...' relative to
# the process's cwd, then '/usr/local/lib/libbarechat_core.so'. Installing
# it into /usr/local/lib (+ ldconfig) is the one path that resolves
# regardless of which directory the entrypoint happens to launch the binary
# from -- this is purely so a missing/wrong-cwd Rust core isn't mistaken for
# a systemd-related failure; it has nothing to do with the thing actually
# being tested here.
COPY libbarechat_core.so /usr/local/lib/libbarechat_core.so
RUN ldconfig
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
