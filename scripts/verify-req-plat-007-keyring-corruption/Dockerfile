# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# REQ-PLAT-007 keyring-corruption fault-injection container.
#
# Purpose: a real, reproducible fault-injection test for the one remaining
# open bullet in requirements/audit/platform.xml's REQ-PLAT-007 -- whether
# BareChat's own app-level code (via flutter_secure_storage_linux's real
# libsecret-backed keyring code, exercised through harness.cpp, which
# #includes that plugin's actual, unmodified SecretStorage class) degrades
# gracefully when the Secret Service keyring beneath it is corrupted, rather
# than a theoretical/static-only argument.
#
# Base: plain Ubuntu 24.04 (not Devuan/OpenRC like
# scripts/verify-req-plat-007-nonsystemd/ -- that test needed a genuinely
# systemd-free init system; this test only needs a D-Bus session bus and a
# real Secret Service provider (gnome-keyring-daemon), which any distro with
# gnome-keyring provides identically regardless of init system. Reusing the
# heavier Devuan/OpenRC setup here would add nothing this test actually
# exercises.
FROM ubuntu:24.04

RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      dbus dbus-x11 \
      gnome-keyring \
      libsecret-1-0 libsecret-1-dev \
      build-essential pkg-config \
      procps psmisc \
      xxd bsdmainutils \
      ca-certificates \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /opt/keyring-test
COPY vendor/ ./vendor/
COPY harness.cpp .
RUN g++ -O2 -std=c++17 harness.cpp -o harness $(pkg-config --cflags --libs libsecret-1)

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
