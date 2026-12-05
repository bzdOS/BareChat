#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_STAND_CURL_NOPROXY
# purpose: Every curl aimed at a stand URL carries `--noproxy '*'` and every
#   room id in a URL is percent-encoded: a stub curl on PATH fails any URL call
#   without the flag or with a raw `!...:...` room id (exit 97, STUB-RED line),
#   so the real scripts/stand_accounts.sh and tool/console/profile_fetch_probe.sh
#   run to their end offline, api_room_state of tool/linux/stand_lib.sh returns
#   the room state (raw id on stdout, encoded id in the URLs), and a mutated
#   copy of each — flag stripped, or the encryption GET rebuilt with the raw id —
#   goes red.
# intent: Prints one line, `TEST: OK n/n` or `TEST: FAIL k of n: <names>`, exit 0/1.
# context: No stand, no display, no network: the stub answers canned JSON per
#   endpoint, so the register calls of stand_accounts.sh (401 UIA, then 200), the probe login and its profile GET
#   succeed without dialing anything. Run from anywhere; the probe runs with
#   the repo root as cwd (it reads the bound out of native/barechat_core).
# END_TEST_STAND_CURL_NOPROXY
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
n=0; bad=""
t() { local name="$1"; shift; n=$((n + 1)); if ! "$@" >/dev/null 2>&1; then bad="$bad $name"; fi; }
fin() {
  if [ -z "$bad" ]; then printf 'TEST: OK %s/%s\n' "$n" "$n"; exit 0; fi
  printf 'TEST: FAIL %s of %s:%s\n' "$(echo $bad | wc -w)" "$n" "$bad"; exit 1
}

HS="http://stand.invalid:8448"   # never dialed: the address only marks stand URLs
ROOM="scen-27134500"

# The stub curl: a URL call without --noproxy appends STUB-RED to $CALLS and
# exits 97; a flagged call is recorded and answered per endpoint so the real
# flows complete. stand_accounts.sh register walks the 401-UIA path first; the probe logs in.
mkdir "$tmp/bin"
cat >"$tmp/bin/curl" <<EOF
#!/bin/sh
np=0; url=""
for a in "\$@"; do
  case "\$a" in --noproxy) np=1 ;; http://*|https://*) url="\$a" ;; esac
done
if [ -n "\$url" ] && [ "\$np" = 0 ]; then
  printf 'STUB-RED: %s\n' "\$*" >>"\$CALLS"
  exit 97
fi
case "\$url" in
  */rooms/!*)  # a room id must travel percent-encoded (%21...%3A), never raw
    printf 'STUB-RED: raw room id in URL: %s\n' "\$url" >>"\$CALLS"
    exit 97 ;;
esac
printf '%s\n' "\$*" >>"\$CALLS"
code=200; body='{}'
case "\$url" in
  */register)
    n=\$(cat "\$REGN" 2>/dev/null || echo 0); n=\$((n + 1)); printf '%s' "\$n" >"\$REGN"
    if [ "\$n" = 1 ]; then
      code=401; body='{"flows":[{"stages":["m.login.dummy"]}],"session":"uiasess1"}'
    else
      body='{"user_id":"@bc_lin_t1:localhost","access_token":"tok1234567890abcdef","device_id":"DEVSTUB"}'
    fi ;;
  */login)
    body='{"user_id":"@stubside_a1:localhost","access_token":"tokABCD","device_id":"DEVSTUB"}' ;;
  */joined_rooms) body='{"joined_rooms":["!room1:localhost"]}' ;;
  */state/m.room.name) body="{\"name\":\"$ROOM\"}" ;;
  */state/m.room.encryption) body='{"algorithm":"m.megolm.v1.aes-sha2"}' ;;
  */profile/*) body='{"displayname":"stub","avatar_url":""}' ;;
esac
prev=""; sent=0
for a in "\$@"; do [ "\$prev" = -o ] && { printf '%s' "\$body" >"\$a"; sent=1; }; prev="\$a"; done
prev=""
for a in "\$@"; do [ "\$prev" = -w ] && printf '%s' "\$(printf '%s' "\$a" | sed "s/%{http_code}/\$code/g; s/%{time_total}/0.021/g")"; prev="\$a"; done
[ "\$sent" = 1 ] || printf '%s' "\$body"
exit 0
EOF
chmod +x "$tmp/bin/curl"

# acc_run <script> <case> <suffix>: real stand_accounts.sh register under the stub
acc_run() { env CALLS="$tmp/$2.calls" REGN="$tmp/$2.regn" PATH="$tmp/bin:$PATH" \
    STAND_HOMESERVER="$HS" STAND_ACCOUNTS_FILE="$tmp/$2.env" "$1" register "$3" \
    >"$tmp/$2.out" 2>&1; }
# probe_run <script> <case>: the real probe under the stub, cwd = repo root
# The probe signs in as an EXISTING account and registers nothing: WL_ACCOUNTS_CMD is a stub that
# hands back a made-up name and password, so no credentials file is read.
cat >"$tmp/accounts_cmd.sh" <<'EOF'
#!/bin/sh
case " $* " in *" --password "*) printf '%s\n' 'pwStub12345' ;; *) printf '%s\n' 'stubside_a1' ;; esac
EOF
chmod +x "$tmp/accounts_cmd.sh"
probe_run() { ( cd "$repo" && env CALLS="$tmp/$2.calls" REGN="$tmp/$2.regn" \
    PATH="$tmp/bin:$PATH" BARECHAT_HS="$HS" WL_USER_A=stub WL_ACCOUNTS="$tmp/none.env" \
    WL_ACCOUNTS_CMD="$tmp/accounts_cmd.sh" bash "$1" ) >"$tmp/$2.out" 2>&1; }
# drive.sh <lib> <calls>: api_room_state of the given stand_lib.sh copy under the stub
cat >"$tmp/drive.sh" <<'EOF'
#!/bin/bash
set -u
lib="$1"; calls="$2"
. "$lib" || exit 1
rs="$(CALLS="$calls" REGN="$calls.regn" PATH="$tmp/bin:$PATH" \
  api_room_state "$HS" stubside_a1 pwSide12345 "$ROOM" "$calls.log")" || exit 1
[ "${rs%%$'\n'*}" = "!room1:localhost" ] || exit 1
room_state_encrypted "${rs#*$'\n'}"
EOF
# drive_run <lib> <case>: drive.sh with the case's calls file (tmp/bin seen inside)
drive_run() { tmp="$tmp" HS="$HS" ROOM="$ROOM" bash "$tmp/drive.sh" "$1" "$tmp/$2.calls"; }

# redcase <name> <cmd...>: a flag-stripped mutant must FAIL and the stub must say why
redcase() { local name="$1"; shift
  n=$((n + 1))
  if "$@" >/dev/null 2>&1; then bad="$bad $name-mutant-passed"; fi
  grep -q '^STUB-RED' "$tmp/$name.calls" 2>/dev/null || bad="$bad $name-no-stubred"
}
# strip <src> <dst>: a copy without the --noproxy flags (the regression this test locks)
strip() { sed "s/--noproxy '\*'//" "$1" >"$2" && chmod +x "$2"; }

# ---- green: the real scripts run to their end, every call flagged
t acc_ok acc_run "$repo/scripts/stand_accounts.sh" acc t1
t acc_recorded grep -q '^bc_lin_t1=' "$tmp/acc.env"
t acc_uia_two_flagged_posts test "$(wc -l <"$tmp/acc.calls")" = 2
t acc_no_red bash -c '! grep -q "^STUB-RED" "$0"' "$tmp/acc.calls"

t probe_ok probe_run "$repo/tool/console/profile_fetch_probe.sh" probe
t probe_verdict grep -q 'measured = 0.021s, http = 200' "$tmp/probe.out"
t probe_pass grep -q '^PASS profile round trip' "$tmp/probe.out"
t probe_two_flagged_calls test "$(wc -l <"$tmp/probe.calls")" = 2   # login, then the profile GET
t probe_no_red bash -c '! grep -q "^STUB-RED" "$0"' "$tmp/probe.calls"

t lib_state_ok drive_run "$repo/tool/linux/stand_lib.sh" lib
t lib_four_flagged_calls test "$(wc -l <"$tmp/lib.calls")" = 4
t lib_no_red bash -c '! grep -q "^STUB-RED" "$0"' "$tmp/lib.calls"
# the last URL (m.room.encryption) carries the percent-encoded room id and the
# raw id stays on the function's stdout (drive.sh asserts it)
t lib_enc_url grep -q '/rooms/%21room1%3Alocalhost/state/m.room.encryption$' "$tmp/lib.calls"

# ---- red: the flag stripped from a copy must be caught by the stub
strip "$repo/scripts/stand_accounts.sh" "$tmp/acc-red.sh"
redcase acc_red acc_run "$tmp/acc-red.sh" acc_red t1
strip "$repo/tool/console/profile_fetch_probe.sh" "$tmp/probe-red.sh"
redcase probe_red probe_run "$tmp/probe-red.sh" probe_red
strip "$repo/tool/linux/stand_lib.sh" "$tmp/lib-red.sh"
redcase lib_red drive_run "$tmp/lib-red.sh" lib_red
# the encryption GET rebuilt with the raw id (the refactoring regression): the
# same stub must red on the unencoded id in that last URL
sed 's|rooms/\$renc/state/m\.room\.encryption|rooms/$rid/state/m.room.encryption|' \
  "$repo/tool/linux/stand_lib.sh" >"$tmp/lib-enc-red.sh" && chmod +x "$tmp/lib-enc-red.sh"
redcase lib_enc_red drive_run "$tmp/lib-enc-red.sh" lib_enc_red

# strip must have found the flags: a silent no-op would make red cases pass-through
t strip_found_flags bash -c '! grep -q -- "--noproxy" "$0"' "$tmp/acc-red.sh"
fin
