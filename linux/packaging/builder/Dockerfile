# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Builder image for the BareChat Linux x86_64 bundle on the oldest glibc we
# support (AlmaLinux 9: glibc 2.34, libstdc++ GLIBCXX 3.4.29). Driven by
# tool/linux/oldest_glibc_build.sh; tagged barechat-builder:alma9-<first 12 hex of
# the sha256 of this file>, so any edit here yields a new image.
# Flutter, the Rust toolchain, pub cache and archives are mounted in, not baked in.
FROM almalinux:9

RUN dnf -y install dnf-plugins-core epel-release \
 && dnf -y config-manager --set-enabled crb \
 && dnf -y install \
      clang cmake ninja-build pkgconf-pkg-config patchelf binutils git tar xz unzip which file rsync \
      gcc gcc-c++ make perl python3 findutils diffutils curl-minimal util-linux \
      gtk3-devel libsecret-devel gstreamer1-devel gstreamer1-plugins-base-devel \
      pulseaudio-libs-devel sqlite-devel libepoxy-devel mesa-libgbm-devel libdrm-devel \
      openssl-devel \
 && dnf -y install libayatana-appindicator-gtk3-devel \
 && dnf clean all

ENV LANG=C.UTF-8
