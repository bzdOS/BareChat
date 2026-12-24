#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_CONSOLE_MEDIA
# purpose: Live round trip of every media kind through bc_console `send-file`
#   and `fetch-media`, in an encrypted and a plain room, on a PRIVATE throwaway
#   homeserver on loopback (never the stand). The receiver's sha256 of the
#   downloaded (decrypted) file must equal the sender's sha256 of the bytes it
#   sent; then the sender redacts the event and the file the receiver already
#   saved must still be on disk with the same sha256.
# input: env TESTHS_BIN (default /var/lib/barechat-autobuild/bin/matrix-hs, run
#   read-only), BC_CONSOLE (default native/barechat_core/target/debug/bc_console),
#   CM_BASE (default /var/tmp/barechat-test), CM_BIG_MB (default 120; 0 = skip; a LIMIT line, not a failure, when the server refuses it as too large), CM_MID_MB (default 48),
#   KEEP=1 keeps the run dir.
# output: one line per room and kind
#   KIND <enc|plain> <kind> <name> size=<n> sent=<sha12> got=<sha12> kept_after_redact=<yes|no> -> OK|FAIL
#   then `TEST: OK n/n` or `TEST: FAIL ...` (rc 0 / 1).
# sideEffects: starts and (trap) stops its own matrix-hs on 127.0.0.1:186xx;
#   two accounts exist on that server only (password from openssl rand, 0600
#   file, never printed). The 120 MB file lives under CM_BASE and is deleted.
# END_TEST_CONSOLE_MEDIA
set -u
here="$(cd "$(dirname "$0")" && pwd)"; root="$(cd "$here/../.." && pwd)"
unset ALL_PROXY all_proxy HTTP_PROXY http_proxy HTTPS_PROXY https_proxy NO_PROXY no_proxy
niceN=(nice -n19 ionice -c3)
BASE="${CM_BASE:-/var/tmp/barechat-test}"; RUN="$BASE/console-media-$$"
BC="${BC_CONSOLE:-$root/native/barechat_core/target/debug/bc_console}"
BIG_MB="${CM_BIG_MB:-120}"
export TESTHS_BIN="${TESTHS_BIN:-/var/lib/barechat-autobuild/bin/matrix-hs}" TESTHS_NAME=localhost TESTHS_DATA="$RUN/hs"
mkdir -p "$RUN" || exit 2
fail_early() { echo "TEST: FAIL $*"; exit 1; }
cleanup() { "$root/tool/linux/tesths/stop.sh" >/dev/null 2>&1; rm -f "$BASE/cm-big-$$.bin"; [ "${KEEP:-0}" = 1 ] || rm -rf "$RUN"; }
trap cleanup EXIT
trap 'exit 130' INT TERM
[ -x "$BC" ] || fail_early "bc_console not built: $BC"

port=""; for p in $(seq 18600 18699); do ss -ltn 2>/dev/null | grep -q "127.0.0.1:$p " || { port=$p; break; }; done
[ -n "$port" ] || fail_early "no free port in 18600-18699"
export TESTHS_ADDR="127.0.0.1:$port"; HS="http://127.0.0.1:$port"
MATRIX_HS_REGISTRATION=open "$root/tool/linux/tesths/start.sh" >/dev/null || fail_early "private homeserver did not start (see $RUN/hs/hs.log)"

PW="$(openssl rand -hex 12)"; printf '%s\n' "$PW" >"$RUN/pw"; chmod 600 "$RUN/pw"
U_A="cma$$"; U_B="cmb$$"
register() {
  python3 -I - "$HS" "$1" "$(cat "$RUN/pw")" <<'PY'
import sys, json, urllib.request, urllib.error
hs, user, pw = sys.argv[1:4]
op = urllib.request.build_opener(urllib.request.ProxyHandler({}))
def post(body):
    r = urllib.request.Request(hs + '/_matrix/client/v3/register', method='POST', data=json.dumps(body).encode(), headers={'Content-Type': 'application/json'})
    try:
        with op.open(r, timeout=30) as f: return f.status, json.load(f)
    except urllib.error.HTTPError as e: return e.code, json.load(e)
st, j = post({'username': user, 'password': pw, 'inhibit_login': True})
st, j = post({'username': user, 'password': pw, 'inhibit_login': True, 'auth': {'type': 'm.login.dummy', 'session': j.get('session', '')}})
sys.exit(0 if st == 200 else 1)
PY
}
register "$U_A" || fail_early "register A failed"; register "$U_B" || fail_early "register B failed"
bca() { BARECHAT_HS="$HS" BARECHAT_DB_PATH="$RUN/db_a" "${niceN[@]}" "$BC" "$1" "$U_A" "@$RUN/pw" "${@:2}"; }
bcb() { BARECHAT_HS="$HS" BARECHAT_DB_PATH="$RUN/db_b" "${niceN[@]}" "$BC" "$1" "$U_B" "@$RUN/pw" "${@:2}"; }
jget() { python3 -I -c 'import sys,json; d=json.loads(sys.stdin.read().strip().splitlines()[-1]); v=d.get(sys.argv[1]); print("" if v is None else v)' "$1"; }

bca login >"$RUN/login_a.json" || fail_early "login A: $(tail -c 300 "$RUN/login_a.json")"
bcb login >"$RUN/login_b.json" || fail_early "login B: $(tail -c 300 "$RUN/login_b.json")"
bcb sync >/dev/null 2>&1   # uploads B's device keys before A encrypts to it
ENC="$(bca create-room "enc room" --encrypt | jget room_id)"; PLAIN="$(bca create-room "plain room" | jget room_id)"
[ -n "$ENC" ] && [ -n "$PLAIN" ] || fail_early "create-room"
for r in "$ENC" "$PLAIN"; do
  bca invite "$r" "@$U_B:localhost" >/dev/null || fail_early "invite"
  bcb join "$r" >/dev/null || fail_early "join"
done
bcb sync >/dev/null 2>&1

# ---- generated files ----
F="$RUN/files"; mkdir -p "$F"
head -c 1000000 /dev/urandom >"$F/отчёт 2026.pdf"
python3 -I - "$F" <<'PY'
import sys, os, zipfile, struct, zlib, io
d = sys.argv[1]
with zipfile.ZipFile(os.path.join(d, 'archive.zip'), 'w') as z: z.writestr('a.txt', os.urandom(2000))
from PIL import Image
im = Image.frombytes('RGB', (64, 48), os.urandom(64 * 48 * 3))
exif = im.getexif(); exif[0x010F] = 'BareChatTestCam'; exif[0x0132] = '2026:12:04 10:00:00'
im.save(os.path.join(d, 'photo.jpg'), 'JPEG', exif=exif)
Image.frombytes('RGB', (16, 16), os.urandom(16 * 16 * 3)).save(os.path.join(d, 'thumb.jpg'), 'JPEG')
Image.frombytes('RGBA', (64, 64), os.urandom(64 * 64 * 4)).save(os.path.join(d, 'sticker.png'), 'PNG')
open(os.path.join(d, 'clip.mp4'), 'wb').write(b'\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42isom' + os.urandom(4000))
open(os.path.join(d, 'voice.ogg'), 'wb').write(b'OggS\x00\x02' + os.urandom(3000))
open(os.path.join(d, 'круг.mp4'), 'wb').write(b'\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42isom' + os.urandom(3000))
PY
# kind|file|extra send-file args|expected msgtype|jq check on fetch line
KINDS=(
  "file|отчёт 2026.pdf||m.file|"
  "file|archive.zip||m.file|"
  "image|photo.jpg|--thumb $F/thumb.jpg|m.image|.has_thumbnail==true"
  "video|clip.mp4||m.video|"
  "voice|voice.ogg|--duration-ms 3000|m.audio|.voice==true"
  "video-note|круг.mp4|--dims 480x480|m.video|.video_note==true"
  "sticker|sticker.png||m.sticker|"
)
if [ "$BIG_MB" -gt 0 ]; then
  head -c $((BIG_MB * 1024 * 1024)) /dev/urandom >"$BASE/cm-big-$$.bin"; mv "$BASE/cm-big-$$.bin" "$F/big-$BIG_MB-mb.bin"
  trap 'rm -f "$F/big-'"$BIG_MB"'-mb.bin"; cleanup' EXIT
  KINDS+=("file|big-$BIG_MB-mb.bin|--wait 900|m.file|")
fi
# largest size under the private server's default 50 MiB upload limit, so a big transfer is always proven
MID_MB="${CM_MID_MB:-48}"
if [ "$MID_MB" -gt 0 ]; then
  head -c $((MID_MB * 1024 * 1024)) /dev/urandom >"$F/mid-$MID_MB-mb.bin"
  KINDS+=("file|mid-$MID_MB-mb.bin|--wait 900|m.file|")
fi

total=0; okc=0; bad=""
check() { total=$((total + 1)); if [ "$1" = ok ]; then okc=$((okc + 1)); else bad="$bad [$2]"; fi; }
for pair in "enc:$ENC" "plain:$PLAIN"; do
  label="${pair%%:*}"; room="${pair#*:}"; out="$RUN/recv-$label"; mkdir -p "$out"
  for spec in "${KINDS[@]}"; do
    IFS='|' read -r kind file extra msgtype jqchk <<<"$spec"
    # shellcheck disable=SC2086
    sent="$(bca send-file "$room" "$F/$file" --kind "$kind" $extra 2>"$RUN/send.err")"; rc=$?
    eid="$(printf '%s' "$sent" | jget event_id)"; ssha="$(printf '%s' "$sent" | jget sha256)"
    if [ $rc -ne 0 ] && [[ "$file" == big-* ]] && printf '%s' "$sent" | grep -q "too large to upload"; then
      # the server's upload limit, not a bug: report it verbatim, do not fake a pass
      echo "LIMIT $label $file: server refused: $(printf '%s' "$sent" | tail -c 400)"; continue
    fi
    if [ $rc -ne 0 ] || [ -z "$eid" ]; then
      echo "KIND $label $kind $file -> FAIL send rc=$rc: $(printf '%s' "$sent" | tail -c 400) $(tail -c 300 "$RUN/send.err")"; check bad "$label/$kind/send"; continue
    fi
    got="$(bcb fetch-media "$room" "$eid" "$out" 2>"$RUN/fetch.err")"; frc=$?
    gsha="$(printf '%s' "$got" | jget sha256)"; gname="$(printf '%s' "$got" | jget name)"; gtype="$(printf '%s' "$got" | jget msgtype)"
    expect_name="$file"; [ "$kind" = sticker ] && expect_name="$file"
    status=OK; why=""
    [ $frc -eq 0 ] || { status=FAIL; why="fetch rc=$frc $(printf '%s' "$got" | tail -c 300)"; }
    [ -n "$gsha" ] && [ "$gsha" = "$ssha" ] || { status=FAIL; why="$why sha mismatch"; }
    [ "$gname" = "$expect_name" ] || { status=FAIL; why="$why name '$gname'"; }
    [ "$gtype" = "$msgtype" ] || { status=FAIL; why="$why msgtype '$gtype' want $msgtype"; }
    [ -z "$jqchk" ] || printf '%s' "$got" | jq -e "$jqchk" >/dev/null 2>&1 || { status=FAIL; why="$why check $jqchk"; }
    disk="$(sha256sum "$out/$expect_name" 2>/dev/null | cut -d' ' -f1)"
    [ "$disk" = "$ssha" ] || { status=FAIL; why="$why disk sha differs"; }
    # redact, then the saved file must still be there, and fetch-media must now say redacted
    bca redact "$room" "$eid" >/dev/null 2>&1 || { status=FAIL; why="$why redact failed"; }
    kept=no; [ "$(sha256sum "$out/$expect_name" 2>/dev/null | cut -d' ' -f1)" = "$ssha" ] && kept=yes
    [ "$kept" = yes ] || { status=FAIL; why="$why file gone after redact"; }
    rr="$(bcb fetch-media "$room" "$eid" "$RUN/redacted-$label" 2>/dev/null)"; rrc=$?
    { [ $rrc -eq 2 ] && [ "$(printf '%s' "$rr" | jget error)" = redacted ]; } || { status=FAIL; why="$why refetch after redact rc=$rrc $(printf '%s' "$rr" | tail -c 200)"; }
    size="$(printf '%s' "$sent" | jget size)"
    echo "KIND $label $kind $file size=$size sent=${ssha:0:12} got=${gsha:0:12} kept_after_redact=$kept -> $status $why"
    [ "$status" = OK ] && check ok || check bad "$label/$kind"
  done
  # view carries the media fields of a fresh event
  vev="$(bca send-file "$room" "$F/archive.zip" --kind file | jget event_id)"
  vv="$(bcb view "$room" 20 2>/dev/null)"
  urlkey=url; [ "$label" = enc ] && urlkey=file_url
  if printf '%s' "$vv" | jq -e --arg e "$vev" --arg k "$urlkey" '.main[] | select(.event_id==$e) | (.name=="archive.zip") and (.mimetype=="application/zip") and (.size>0) and (.[$k] | startswith("mxc://"))' >/dev/null 2>&1; then
    echo "VIEW $label media fields $urlkey mimetype size name -> OK"; check ok x
  else echo "VIEW $label -> FAIL $(printf '%s' "$vv" | tail -c 300)"; check bad "$label/view"; fi
done
if [ "$okc" -eq "$total" ] && [ "$total" -gt 0 ]; then echo "TEST: OK $okc/$total"; exit 0; fi
echo "TEST: FAIL $okc/$total failed:$bad"; exit 1
