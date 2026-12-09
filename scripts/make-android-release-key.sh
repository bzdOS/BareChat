#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# Makes BareChat's own Android release key.
#
# Usage: scripts/make-android-release-key.sh <dir>
# Writes <dir>/release.jks (RSA 4096, alias barechat, 10000 days, CN=BareChat) and
# <dir>/keypass (random password), both mode 600. Refuses to overwrite either.
# The password is never printed and never on a command line: keytool reads it
# through -storepass:file / -keypass:file.
# Then: BARECHAT_ANDROID_KEYSTORE=<dir>/release.jks BARECHAT_ANDROID_KEYPASS_FILE=<dir>/keypass
set -euo pipefail
[ "$#" -eq 1 ] || { echo "usage: $0 <dir>" >&2; exit 64; }
DIR="$1"
mkdir -p "$DIR"
chmod 700 "$DIR"
[ ! -e "$DIR/release.jks" ] || { echo "error: $DIR/release.jks exists, refusing to overwrite" >&2; exit 1; }
[ ! -e "$DIR/keypass" ] || { echo "error: $DIR/keypass exists, refusing to overwrite" >&2; exit 1; }
command -v keytool >/dev/null || { echo "error: keytool not found" >&2; exit 1; }
umask 077
head -c 24 /dev/urandom | base64 | tr -d '=+/\n' > "$DIR/keypass"
chmod 600 "$DIR/keypass"
if ! keytool -genkeypair -keyalg RSA -keysize 4096 -alias barechat -validity 10000 \
    -dname "CN=BareChat" -keystore "$DIR/release.jks" \
    -storepass:file "$DIR/keypass" -keypass:file "$DIR/keypass" >/dev/null 2>&1; then
  rm -f "$DIR/release.jks" "$DIR/keypass"
  echo "error: keytool failed, nothing left behind" >&2
  exit 1
fi
chmod 600 "$DIR/release.jks"
echo "release key written: $DIR/release.jks (password in $DIR/keypass)"
