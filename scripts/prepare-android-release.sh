#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2019-Present Christian Kußowski
# SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

set -euo pipefail
cd android

# The alias is BareChat's own key, not upstream's. This said `key` — FluffyChat's
# alias — which no key in this project has, so signing would have failed at the
# first release with "alias does not exist" rather than at any earlier point.
: "${FDROID_KEY:?FDROID_KEY is not set — the release keystore, base64 of the .p12}"
: "${FDROID_KEY_PASS:?FDROID_KEY_PASS is not set}"

# printf, not echo: a base64 blob starting with a dash is an option to echo in
# some shells, and `echo $VAR` unquoted would also collapse whitespace.
printf '%s' "$FDROID_KEY" | base64 --decode --ignore-garbage > key.jks
# Truncate rather than append: this file accumulated duplicate keys on any
# second run, and Gradle silently takes the LAST value for a repeated property.
{
  printf 'storePassword=%s\n' "$FDROID_KEY_PASS"
  printf 'keyPassword=%s\n'   "$FDROID_KEY_PASS"
  printf 'keyAlias=barechat\n'
  printf 'storeFile=../key.jks\n'
} > key.properties
chmod 600 key.properties key.jks

if [ -n "${PLAYSTORE_DEPLOY_KEY:-}" ]; then
  printf '%s' "$PLAYSTORE_DEPLOY_KEY" > keys.json
  chmod 600 keys.json
else
  echo "PLAYSTORE_DEPLOY_KEY is empty — the build will sign but the Play upload cannot run" >&2
fi
ls | grep key
bundle install
bundle update fastlane
bundle exec fastlane set_build_code_internal
cd ..
