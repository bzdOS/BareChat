#!/bin/sh
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_E2E_GITFETCH
# purpose: Loopback acceptance gate for the vendored mrgd:// git-remote helper.
# intent: Proves object delivery through mrgd:// on 127.0.0.1 only and that a
#   repeated fetch is a no-op (git does not re-fetch what it already has).
# input:  env MESH_BIN, HELPER_BIN (optional, else built from vendored source),
#         TARGET_DIR (default target-e2e-gitfetch), WAIT_S (default 180)
# output: "GITFETCH PASS ..." on success, "GITFETCH FAIL <reason>" on failure
# sideEffects: builds vendored matrix-hs; runs two loopback matrix-hs nodes and
#   git fetch over mrgd:// inside a temp work dir; no public listeners.
# END_E2E_GITFETCH
set -u
umask 077
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
WAIT=${WAIT_S:-180}
ROOT=""
log() { echo "e2e-gitfetch: $*" >&2; }
cleanup() {
	if [ -n "${ROOT:-}" ] && [ -d "$ROOT" ]; then
		for p in "$ROOT"/a/matrix-hs.pid "$ROOT"/b/matrix-hs.pid "$ROOT"/a/serve.pid "$ROOT"/b/serve.pid; do
			[ -f "$p" ] && kill "$(cat "$p")" 2>/dev/null || true
		done
	fi
}
verdict() {
	echo "GITFETCH $1: $2"
	cleanup
	if [ "$1" = PASS ]; then exit 0; else exit 1; fi
}
trap cleanup EXIT INT TERM

for _t in curl jq git python3 timeout; do
	command -v "$_t" >/dev/null 2>&1 || verdict FAIL "missing-tool-$_t"
done

# build:start
# purpose: build vendored matrix-hs (serves as git-remote-mrgd via argv[0]) into
#   a scenario-private target dir; no network, source is vendored+pin-checked.
# build:end
TARGET_DIR="${TARGET_DIR:-$REPO/target-e2e-gitfetch}"; export TARGET_DIR
mkdir -p "$TARGET_DIR" || verdict FAIL "target-dir-mkdir"
if [ -z "${MESH_BIN:-}" ]; then
	log "building vendored matrix-hs into $TARGET_DIR"
	(cd "$REPO/native/barechat_core/vendor/matrix-hs" && CARGO_TARGET_DIR="$TARGET_DIR" cargo build -q --features cluster,http-client --bin matrix-hs > "$TARGET_DIR/build-mesh.log" 2>&1) || { tail -40 "$TARGET_DIR/build-mesh.log" >&2; verdict FAIL "mesh-build-failed"; }
	MESH_BIN="$TARGET_DIR/debug/matrix-hs"
fi
if [ -z "${HELPER_BIN:-}" ]; then
	HELPER_BIN="$TARGET_DIR/debug/matrix-hs"
fi
[ -x "$MESH_BIN" ] || verdict FAIL "mesh-bin-missing"
[ -x "$HELPER_BIN" ] || verdict FAIL "helper-bin-missing"

ROOT=$(mktemp -d "${TMPDIR:-/tmp}/e2e-gitfetch.XXXXXX") || verdict FAIL "root-mkdir"
chmod 700 "$ROOT"
log "root=$ROOT"

free_port() {
	_p=$1; _avoid="$2"
	while [ "$_p" -lt 28600 ]; do
		case " $_avoid " in *" $_p "*) _p=$((_p + 1)); continue ;; esac
		python3 -c "import socket,sys; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1); s.settimeout(0.2)
try:
 s.bind(('127.0.0.1',int(sys.argv[1]))); s.close(); sys.exit(0)
except Exception:
 sys.exit(1)" "$_p" && { echo "$_p"; return 0; }
		_p=$((_p + 1))
	done
	return 1
}
TAKEN=""
HA=$(free_port 28400 "$TAKEN"); [ -n "$HA" ] || verdict FAIL "no-free-port"; TAKEN="$TAKEN $HA"
ZA=$(free_port 28400 "$TAKEN"); [ -n "$ZA" ] || verdict FAIL "no-free-port"; TAKEN="$TAKEN $ZA"
HB=$(free_port 28400 "$TAKEN"); [ -n "$HB" ] || verdict FAIL "no-free-port"; TAKEN="$TAKEN $HB"
ZB=$(free_port 28400 "$TAKEN"); [ -n "$ZB" ] || verdict FAIL "no-free-port"; TAKEN="$TAKEN $ZB"

log "start matrix-hs nodes a=127.0.0.1:$HA b=127.0.0.1:$HB"
KPSK=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')
for L in a b; do
	eval "H=\$H$(echo $L | tr ab AB); Z=\$Z$(echo $L | tr ab AB)"
	if [ "$L" = "a" ]; then PZ="$ZB"; else PZ="$ZA"; fi
	mkdir -p "$ROOT/$L/data" "$ROOT/$L/hub"
	_s=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')
	_rtok=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
	printf '%s\n' "$_rtok" > "$ROOT/$L/reg.token"
	(
		cd "$ROOT/$L" || exit 1
		export MATRIX_HS_DATA_DIR="$ROOT/$L/data"
		export MATRIX_HS_LISTEN="127.0.0.1:$H"
		export MATRIX_HS_SERVER_NAME="node-$L.test"
		export MATRIX_HS_NODE_ID="node-$L"
		export MATRIX_HS_ZENOH_LISTEN="tcp/127.0.0.1:$Z"
		export MATRIX_HS_ZENOH_CONNECT="tcp/127.0.0.1:$PZ"
		export MATRIX_HS_ZENOH_SCOUTING="off"
		export MATRIX_HS_ZENOH_PREFIX="mrgd/gitfetch/room"
		export MATRIX_HS_KEYS_PREFIX="mrgd/gitfetch/keys"
		export MATRIX_HS_BARRIER_KEY="mrgd/gitfetch/barrier"
		export MATRIX_HS_KEYS_PSK="$KPSK"
		export MATRIX_HS_TOKEN_SECRET="$_s"
		export MATRIX_HS_REGISTRATION_TOKEN_FILE="$ROOT/$L/reg.token"
		export MATRIX_HS_CATCHUP_INTERVAL_SECS="5"
		exec "$MESH_BIN" >"$ROOT/$L/hs.out" 2>"$ROOT/$L/hs.err"
	) &
	echo $! > "$ROOT/$L/matrix-hs.pid"
done

wait_http() {
	_u=$1; _d=$2; _i=0
	while [ "$_i" -lt "$_d" ]; do
		curl --noproxy '*' -s -m 3 -o /dev/null "$_u" && return 0
		_i=$((_i + 1)); sleep 1
	done
	return 1
}
wait_http "http://127.0.0.1:$HA/_matrix/client/versions" 90 || { tail -40 "$ROOT/a/hs.err" >&2; verdict FAIL "a-not-ready"; }
wait_http "http://127.0.0.1:$HB/_matrix/client/versions" 90 || { tail -40 "$ROOT/b/hs.err" >&2; verdict FAIL "b-not-ready"; }
log "nodes ready"

register() {
	_hs=$1; _u=$2; _p=$3; _tokf=$4
	# UIA: server issues session, then requires m.login.registration_token (one-time token file).
	# Retry while the node is catching up (503 M_LIMIT_EXCEEDED) — gate opens after peer sync.
	_i=0
	while [ "$_i" -lt 90 ]; do
		_r1=$(curl --noproxy '*' -s -m 10 -X POST "$_hs/_matrix/client/v3/register" \
			-H 'Content-Type: application/json' -d "{\"username\":\"$_u\",\"password\":\"$_p\"}")
		_sess=$(echo "$_r1" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('session',''))" 2>/dev/null)
		_err=$(echo "$_r1" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('errcode',''))" 2>/dev/null)
		if [ -n "$_sess" ]; then break; fi
		if [ "$_err" != "M_LIMIT_EXCEEDED" ]; then break; fi
		_i=$((_i + 1)); sleep 1
	done
	_rtok=$(cat "$_tokf")
	_r=$(curl --noproxy '*' -s -m 10 -X POST "$_hs/_matrix/client/v3/register" \
		-H 'Content-Type: application/json' \
		-d "{\"username\":\"$_u\",\"password\":\"$_p\",\"auth\":{\"type\":\"m.login.registration_token\",\"token\":\"$_rtok\",\"session\":\"$_sess\"}}")
	echo "$_r" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('access_token',''))" 2>/dev/null
}
TA=$(register "http://127.0.0.1:$HA" gita gita12345 "$ROOT/a/reg.token")
TB=$(register "http://127.0.0.1:$HB" gitb gitb12345 "$ROOT/b/reg.token")
[ -n "$TA" ] || verdict FAIL "register-a-failed"
[ -n "$TB" ] || verdict FAIL "register-b-failed"
log "registered"

GIT_ROOM="mrgd-git-transport"
UA="http://127.0.0.1:$HA"; UB="http://127.0.0.1:$HB"

create_room() {
	_hs=$1; _tok=$2; _alias=$3
	curl --noproxy '*' -s -m 10 -X POST "$_hs/_matrix/client/v3/createRoom" \
		-H "Authorization: Bearer $_tok" -H 'Content-Type: application/json' \
		-d "{\"room_alias_name\":\"$_alias\",\"name\":\"$_alias\",\"preset\":\"private_chat\"}" \
		| python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('room_id',''))" 2>/dev/null
}
RID=$(create_room "$UA" "$TA" "$GIT_ROOM")
[ -n "$RID" ] || verdict FAIL "room-create-failed"
log "room=$RID"

ENC_RID=$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=''))" "$RID")
# invite B on A's server (federation/mesh delivers invite to B)
curl --noproxy '*' -s -m 10 -X POST "$UA/_matrix/client/v3/rooms/$ENC_RID/invite" \
	-H "Authorization: Bearer $TA" -H 'Content-Type: application/json' \
	-d '{"user_id":"@gitb:node-b.test"}' >/dev/null 2>&1 || true
# wait until B sees the invite, then join on B
_i=0
while [ "$_i" -lt 90 ]; do
	_inv=$(curl --noproxy '*' -s -m 10 "$UB/_matrix/client/v3/sync?timeout=0" -H "Authorization: Bearer $TB" 2>/dev/null | python3 -c "import sys,json
try:
 d=json.load(sys.stdin); inv=d.get('rooms',{}).get('invite',{}); print('yes' if inv else '')
except Exception: print('')" 2>/dev/null)
	if [ "$_inv" = "yes" ]; then break; fi
	_i=$((_i + 1)); sleep 1
done
[ "$_i" -lt 90 ] || log "warn: invite not seen by B after 90s, trying join anyway"
curl --noproxy '*' -s -m 10 -X POST "$UB/_matrix/client/v3/rooms/$ENC_RID/join" \
	-H "Authorization: Bearer $TB" -H 'Content-Type: application/json' -d '{}' >/dev/null 2>&1 || true
# wait until A sees B joined (room member) / B sees room joined
_i=0
while [ "$_i" -lt 60 ]; do
	_j=$(curl --noproxy '*' -s -m 10 "$UB/_matrix/client/v3/joined_rooms" -H "Authorization: Bearer $TB" 2>/dev/null | python3 -c "import sys,json
try:
 d=json.load(sys.stdin); rs=d.get('joined_rooms',[]); print('yes' if any('$RID' in r for r in rs) else '')
except Exception: print('')" 2>/dev/null)
	if [ "$_j" = "yes" ]; then break; fi
	_i=$((_i + 1)); sleep 1
done
log "joined (B saw invite/join after ${_i}s)"

# source repo (author identity local to temp repo only)
mkdir -p "$ROOT/src"
git -C "$ROOT/src" init -q
git -C "$ROOT/src" config user.email test@test
git -C "$ROOT/src" config user.name test
echo hello > "$ROOT/src/f"
git -C "$ROOT/src" add f
git -C "$ROOT/src" commit -qm init
REV0=$(git -C "$ROOT/src" rev-parse --verify HEAD)

git clone -q "$ROOT/src" "$ROOT/a/repo"
git clone -q "$ROOT/src" "$ROOT/b/repo"
git -C "$ROOT/a/repo" config user.email test@test
git -C "$ROOT/a/repo" config user.name test
git -C "$ROOT/b/repo" config user.email test@test
git -C "$ROOT/b/repo" config user.name test
log "repos ready rev0=$REV0"

# serve leg on A: announces refs and serves pack offers (argv[0] dispatch)
ln -sf "$HELPER_BIN" "$ROOT/git-remote-mrgd"
(
	cd "$ROOT/a/repo" || exit 1
	export MRGD_GIT_HS="$UA"
	export MRGD_GIT_TOKEN="$TA"
	export MRGD_GIT_USER="@gita:localhost"
	export MRGD_GIT_ROOM="$GIT_ROOM"
	export MRGD_GIT_SELF="a"
	export MRGD_GIT_REPO_DIR="$ROOT/a/repo"
	export MRGD_GIT_SERVE=1
	"$ROOT/git-remote-mrgd" > "$ROOT/a/serve.out" 2> "$ROOT/a/serve.err"
) &
echo $! > "$ROOT/a/serve.pid"
sleep 2
kill -0 "$(cat "$ROOT/a/serve.pid")" 2>/dev/null || { tail -40 "$ROOT/a/serve.err" >&2; verdict FAIL "serve-a-died"; }

# A commits a new object and we wait for re-announce
echo world >> "$ROOT/a/repo/f"
git -C "$ROOT/a/repo" add f
git -C "$ROOT/a/repo" commit -qm "new-object"
REV_A=$(git -C "$ROOT/a/repo" rev-parse --verify HEAD)
log "A rev=$REV_A"
_i=0
until curl --noproxy '*' -s -m 10 "$UA/_matrix/client/v3/rooms/$ENC_RID/messages?dir=b&limit=30" \
		-H "Authorization: Bearer $TA" | grep -q "$REV_A"; do
	kill -0 "$(cat "$ROOT/a/serve.pid")" 2>/dev/null || { tail -40 "$ROOT/a/serve.err" >&2; verdict FAIL "serve-a-died-before-reannounce"; }
	_i=$((_i + 1)); [ "$_i" -le 90 ] || verdict FAIL "reannounce-missing-newsha"
	sleep 1
done
# also wait for B's node to replicate the reannounce (zenoh convergence)
_i=0
until curl --noproxy '*' -s -m 10 "$UB/_matrix/client/v3/rooms/$ENC_RID/messages?dir=b&limit=30" \
		-H "Authorization: Bearer $TB" | grep -q "$REV_A"; do
	_i=$((_i + 1)); [ "$_i" -le 90 ] || verdict FAIL "reannounce-not-replicated-to-b"
	sleep 1
done
log "A re-announced $REV_A (seen by B)"

run_fetch() {
	_out=$1; _rc=$2
	(
		cd "$ROOT/b/repo" || exit 1
		export MRGD_GIT_HS="$UB"
		export MRGD_GIT_TOKEN="$TB"
		export MRGD_GIT_USER="@gitb:localhost"
		export MRGD_GIT_ROOM="$GIT_ROOM"
		export MRGD_GIT_SELF="b"
		export PATH="$ROOT:$PATH"
		git remote add mrgd_a "mrgd://a/hub" 2>/dev/null || true
		timeout 90 git fetch mrgd_a >"$_out" 2>&1; echo $? > "$_rc"
	)
}

run_fetch "$ROOT/b/fetch1.out" "$ROOT/b/fetch1.rc"
REV_B=$(git -C "$ROOT/b/repo" rev-parse --verify refs/remotes/mrgd_a/main 2>/dev/null || git -C "$ROOT/b/repo" rev-parse --verify refs/remotes/mrgd_a/master 2>/dev/null || echo "")
FETCH1_RC=$(cat "$ROOT/b/fetch1.rc" 2>/dev/null || echo nc)
git -C "$ROOT/b/repo" count-objects -v > "$ROOT/b/obj1.txt"

run_fetch "$ROOT/b/fetch2.out" "$ROOT/b/fetch2.rc"
git -C "$ROOT/b/repo" count-objects -v > "$ROOT/b/obj2.txt"
REV_B2=$(git -C "$ROOT/b/repo" rev-parse --verify refs/remotes/mrgd_a/main 2>/dev/null || git -C "$ROOT/b/repo" rev-parse --verify refs/remotes/mrgd_a/master 2>/dev/null || echo "")
FETCH2_RC=$(cat "$ROOT/b/fetch2.rc" 2>/dev/null || echo nc)

room_msgs() {
	curl --noproxy '*' -s -m 10 "$UA/_matrix/client/v3/rooms/$ENC_RID/messages?dir=b&limit=50" \
		-H "Authorization: Bearer $TA" | python3 -c "import sys,json
try:
 d=json.load(sys.stdin)
 for e in d.get('chunk',[]):
  b=e.get('content',{}).get('body','')
  if b: print(b)
except Exception:
 pass"
}
room_msgs > "$ROOT/room1.txt"
FREQ1=$(grep -c FETCH_REQ "$ROOT/room1.txt" 2>/dev/null || echo 0)

echo "===GITFETCH EVIDENCE==="
echo "RID=$RID"
echo "REV_A=$REV_A"
echo "REV_B=${REV_B:-none}"
echo "REV_B2=${REV_B2:-none}"
echo "FETCH1_RC=$FETCH1_RC FETCH2_RC=$FETCH2_RC"
echo "FREQ_AFTER_FETCH1=$FREQ1"
echo "===OBJ1==="; cat "$ROOT/b/obj1.txt"
echo "===OBJ2==="; cat "$ROOT/b/obj2.txt"
echo "===FETCH1==="; tail -20 "$ROOT/b/fetch1.out"
echo "===FETCH2==="; tail -20 "$ROOT/b/fetch2.out"
echo "===ROOM==="; grep -E 'FETCH_REQ|PACK_OFFER|REFS_DECLARE|mxc' "$ROOT/room1.txt" || true

if grep -Eq '404|room not found|M_NOT_FOUND' "$ROOT/a/serve.out" "$ROOT/a/serve.err" "$ROOT/b/serve.out" "$ROOT/b/serve.err" "$ROOT/b/fetch1.out" "$ROOT/b/fetch2.out" 2>/dev/null; then
	verdict FAIL "notfound-in-logs"
fi
[ "$FETCH1_RC" = "0" ] || { tail -20 "$ROOT/b/fetch1.out" >&2; verdict FAIL "fetch1-exit=$FETCH1_RC"; }
[ -n "$REV_B" ] || verdict FAIL "fetch1-no-remote-tracking-ref"
[ "$REV_B" = "$REV_A" ] || verdict FAIL "fetch1-revb-ne-reva"
grep -q FETCH_REQ "$ROOT/room1.txt" || verdict FAIL "room-no-fetchreq"
grep -q '"mxc":"mxc://' "$ROOT/room1.txt" || verdict FAIL "room-no-packoffer-mxc"
[ "$FETCH2_RC" = "0" ] || { tail -20 "$ROOT/b/fetch2.out" >&2; verdict FAIL "fetch2-exit=$FETCH2_RC"; }
[ "$REV_B2" = "$REV_A" ] || verdict FAIL "fetch2-revb-moved"
cmp -s "$ROOT/b/obj1.txt" "$ROOT/b/obj2.txt" || verdict FAIL "fetch2-not-noop-objects"

verdict PASS "mrgd-fetch-circle revb=$REV_B freq=$FREQ1 obj-noop=yes"
