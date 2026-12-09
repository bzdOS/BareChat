#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_WL_SCENARIO
# purpose: Offline test of wl_scenario.sh with stubs for sway, swaymsg, wtype, grim, the accessibility-tree
#   reader, curl, the keyring and session bus, the app, the server scripts, the peer and the accounts script.
#   Frames are text files named after the step; the tree stub shows what the last frame shows (the fixtures are
#   the model of the app). ImageMagick and tesseract stubs exist only to FAIL the run if anything calls them:
#   no state of the app is ever read from a frame.
# intent: Checks the order of the blocks, that the server is stopped and started, that every
#   recorded process is gone after a failure in the middle, that the server is brought back when
#   the run dies while it is down, that the last line names the failing step, and that a password
#   is never in any argv. Prints `TEST: OK n/n` or `TEST: FAIL k of n: <names>`, exit 0/1.
# context: STAND_TEST_WL_DIR points at another copy of tool/linux (default: this one); the test
#   builds a mutated copy itself when WL_TEST_MUTATE=1 (a deliberately broken scenario: the
#   stop.sh call removed), which must turn the test red. A sleep stub scales the scenario's
#   scripted pauses 100x down so the whole suite fits a 165 s command cap; wait bounds stay
#   wall-clock, so failure notes may report shorter delays than a live run.
# END_TEST_WL_SCENARIO
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; dir="${STAND_TEST_WL_DIR:-$here}"
. "$here/l10n_re.sh"; export -f l10n_re login_form_re   # needles built from the arb files; the stubs and fixtures below run in child shells
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
SECRET=pw-Sekret-9f3k
RUN=123456; ROOM="scn-$RUN"
AGSHA="$(printf "%s" "agent-ping-$RUN" | sha256sum | cut -c1-8)"   # what agent_stub.py puts after the model name
sha8() { printf "%s" "$1" | sha256sum | cut -c1-8; }
H_SW="$(sha8 "agent-switch-$RUN")"; H_KO="$(sha8 "agent-key-ok-$RUN")"; H_NO="$(sha8 "agent-net-ok-$RUN")"; H_TW="$(sha8 "agent-two-$RUN")"; H_EF="$(sha8 "agent-effort-$RUN")"
# the scenario under test lives in a copy so that it finds its own repo layout
mkdir -p "$tmp/repo/tool" "$tmp/repo/scripts"; cp -r "$dir" "$tmp/repo/tool/linux"
# the whole shared tool/scenario, as production ships it (spare_node.sh archives all of it); only tests and caches stay out.
# WL_TEST_SCN_SKIP names one file to leave out (falsification: a module the scripts import must make the cases fail)
mkdir -p "$tmp/repo/tool/scenario"
for f in "$dir"/../scenario/*; do b="${f##*/}"; case "$b" in test_*|__pycache__) continue;; esac; [ "$b" = "${WL_TEST_SCN_SKIP:-}" ] && continue; cp -r "$f" "$tmp/repo/tool/scenario/"; done
if [ "${WL_TEST_MUTATE:-0}" = 1 ]; then sed -i '/WL_HS_DIR\/stop.sh/d' "$tmp/repo/tool/linux/wl_scenario.sh"; fi
# deliberately broken copies for the semantics-act cases: sem_act never acts / sem_field never reads
if [ "${WL_TEST_MUTATE:-0}" = noact ]; then sed -i 's/^sem_act() {$/sem_act() { return 1/' "$tmp/repo/tool/linux/wl_scenario.sh"; fi
if [ "${WL_TEST_MUTATE:-0}" = nofield ]; then sed -i 's/^sem_field() {$/sem_field() { return 1/' "$tmp/repo/tool/linux/wl_scenario.sh"; fi
# deliberately broken copies for the tree-read group (falsification): an old frame read put back into room_state / net_down /
# net_up (a call of a frame reader), or net_down reading the frame text instead of the tree
if [ "${WL_TEST_MUTATE:-0}" = ocr_room ]; then sed -i '/^banner_re=/a identify "$out/06-chat-room-state.png" >/dev/null 2>\&1' "$tmp/repo/tool/linux/wl_scenario.sh"; fi
if [ "${WL_TEST_MUTATE:-0}" = ocr_net_down ]; then sed -i 's/shot 11-net-down net_down;/shot 11-net-down net_down; tesseract "$out\/11-net-down.png" x >\/dev\/null 2>\&1;/' "$tmp/repo/tool/linux/wl_scenario.sh"; fi
if [ "${WL_TEST_MUTATE:-0}" = ocr_net_up ]; then sed -i 's/^  shot 12-net-up net_up$/  shot 12-net-up net_up; magick "$out\/12-net-up.png" x.png >\/dev\/null 2>\&1/' "$tmp/repo/tool/linux/wl_scenario.sh"; fi
if [ "${WL_TEST_MUTATE:-0}" = frame_net_down ]; then sed -i 's/shot 11-net-down net_down; sem_has "$offline_re"; src=$?/shot 11-net-down net_down; grep -Eiq "$offline_re" "$out\/11-net-down.png"; src=$?/' "$tmp/repo/tool/linux/wl_scenario.sh"; fi
# falsification of the location-entry read: the chooser is read without --role text (the 05.12 bug: the window answered)
if [ "${WL_TEST_MUTATE:-0}" = locrole ]; then sed -i 's/ field --regex --role text / field --regex /' "$tmp/repo/tool/linux/wl_scenario.sh"; fi
scn="$tmp/repo/tool/linux/wl_scenario.sh"
mkdir -p "$tmp/bin" "$tmp/hs" "$tmp/fix" "$tmp/out"; ev="$tmp/events"; : >"$ev"
# --- stubs ---
w() { cat >"$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
w sway <<S
#!/bin/sh
echo \$\$ >>"$tmp/sway.pids"
: >"\$XDG_RUNTIME_DIR/wayland-1"; : >"\$XDG_RUNTIME_DIR/sway-ipc.1.sock"
exec sleep 60
S
w swaymsg <<S
#!/bin/sh
echo "swaymsg \$*" >>"$ev"
S
w wtype <<S
#!/bin/sh
echo "wtype \$*" >>"$ev"
for a in "\$@"; do [ "\$a" = - ] && { cat >"$tmp/last_typed"; cat "$tmp/last_typed" >>"$tmp/stdin"; }; done
exit 0
S
w grim <<S
#!/bin/sh
f="$tmp/fix/\$(basename "\$1" .png)"
if [ -f "\$f.late" ] && [ -f "\$f.seen" ]; then f="\$f.late"; fi
[ -f "\$f.late" ] && : >"\$f.seen"
if [ -f "\$f.search" ] && [ "\$(grep -o -F "$ROOM" "$tmp/stdin" 2>/dev/null | wc -l)" -ge "\$(cat "$tmp/search_min")" ]; then f="\$f.search"; fi
AP="\$(ls -t "$tmp"/out*/scn-*/agent-stub.out 2>/dev/null | head -1 | xargs -r sed -n 's/^PORT //p')"
if [ -f "\$f" ]; then sed "s/@ROOM@/$ROOM/g; s/@RUN@/$RUN/g; s/@APORT@/\$AP/g; s/@AGSHA@/$AGSHA/g; s/@H_SW@/$H_SW/g; s/@H_KO@/$H_KO/g; s/@H_NO@/$H_NO/g; s/@H_TW@/$H_TW/g; s/@H_EF@/$H_EF/g" "\$f" >"\$1"; else echo unknown-screen >"\$1"; fi
cp "\$1" "$tmp/lastframe"
S
# the frame readers: any call is recorded and fails (frames_called is checked by the no_frame_helper_called tests)
for h in magick identify tesseract convert; do
w $h <<S
#!/bin/sh
echo "$h \$*" >>"$tmp/frames_called"
exit 97
S
done
# the accessibility-tree reader (wl_semantics.py): $tmp/sem_mode = hit (every needle is in the tree) |
# miss (none is) | absent (the reader says UNAVAILABLE, as without an a11y bus) | unset = frame: the tree shows
# what the last fixture frame shows (has greps the needle in it, text prints it), so the fixtures stay the model of the app
w sem <<S
#!/bin/sh
printf '%s\n' "sem \$*" >>"$tmp/sem.calls"
# sem_hang = "<needle substring>": a has call that carries the needle never answers (the caller's timeout kills it: rc 124)
if [ -f "$tmp/sem_hang" ] && [ "\$1" = has ]; then
  case "\$*" in *"\$(cat "$tmp/sem_hang")"*) exec /usr/bin/sleep 30 ;; esac
fi
# sem_down_nth = "<needle substring>:<N>": the Nth call that carries the needle finds no tree (rc 2, as without an a11y bus)
if [ -f "$tmp/sem_down_nth" ]; then
  sdn_needle="\$(cut -d: -f1 "$tmp/sem_down_nth")"; sdn_n="\$(cut -d: -f2 "$tmp/sem_down_nth")"
  case "\$*" in *"\$sdn_needle"*)
    echo x >>"$tmp/sem_down_hits"
    if [ "\$(wc -l <"$tmp/sem_down_hits")" -ge "\$sdn_n" ]; then echo "UNAVAILABLE no accessibility bus: stub"; exit 2; fi ;;
  esac
fi
# acc_has_miss = "<N>": the first N has calls that carry the Accept needle say "not in the tree" (rc 1); later ones answer as the frame does
if [ -f "$tmp/acc_has_miss" ] && [ "\$1" = has ]; then
  case "\$*" in *"принять"*)
    # the hit log stops one past N (the first call that is let through), so later has calls of the run do not count
    if [ "\$(wc -l <"$tmp/acc_has_hits" 2>/dev/null || echo 0)" -le "\$(cat "$tmp/acc_has_miss")" ]; then echo x >>"$tmp/acc_has_hits"; fi
    if [ "\$(wc -l <"$tmp/acc_has_hits")" -le "\$(cat "$tmp/acc_has_miss")" ]; then exit 1; fi ;;
  esac
fi
# act_miss_accept: an act that carries the Accept needle finds no node (rc 1), the other acts go on as act_mode says
if [ -f "$tmp/act_miss_accept" ] && [ "\$1" = act ]; then
  case "\$*" in *"принять"*) printf '%s\n' "sem \$*" >>"$ev"; echo "MISS stub: no node matches" >&2; exit 1 ;; esac
fi
# the fake app's network side: the chip press asks the stub for the model list, the send press posts the typed message
if [ "\$1" = act ]; then
  case "\$*" in
    *" · "*) python3 "$tmp/agent_post.py" "$tmp" models >>"$tmp/agent_post.out" 2>&1 ;;
    *"отправить"*) python3 "$tmp/agent_post.py" "$tmp" chat "$RUN" >>"$tmp/agent_post.out" 2>&1 ;;
    # the fake app's own choices: an option click of the picker sets the model (or the effort) the next send carries
    *"^stub-"*|*"(high|высокий)"*) python3 "$tmp/agent_post.py" "$tmp" pick "\$*" >>"$tmp/agent_post.out" 2>&1 ;;
  esac
fi
[ "\$1" = act ] && printf '%s\n' "sem \$*" >>"$ev"
# act: \$tmp/act_mode = unset or ok (the app took the action) | fail (no such node / no action: rc 1, reason on stderr) | unavailable.
# field: prints $tmp/field_text when that file exists (rc 0), else the line(s) of the last frame the needle matches (rc 1 when none); independent of sem_mode
if [ "\$1" = act ]; then
  case "\$(cat "$tmp/act_mode" 2>/dev/null)" in
    fail) echo "MISS stub: no node matches" >&2; exit 1 ;;
    unavailable) echo "UNAVAILABLE no accessibility bus: stub"; exit 2 ;;
    *) exit 0 ;;
  esac
fi
if [ "\$1" = field ]; then
  [ -f "$tmp/field_text" ] && { cat "$tmp/field_text"; exit 0; }
  for n in "\$@"; do last="\$n"; done
  grep -Ei -- "\$last" "$tmp/lastframe" 2>/dev/null; exit \$?
fi
if [ "\$1" = tree ]; then
  printf '0\tframe\tshowing,visible\t0,0,1280,800\tBareChat\t\n1\tlabel\tvisible\t-1,-1,-1,-1\t1 комната соответствует be_alice_x1y2z3\t\n'; exit 0
fi
case "\$(cat "$tmp/sem_mode" 2>/dev/null)" in
  hit) [ "\$1" = text ] && echo "BareChat tree"; exit 0 ;;
  miss) exit 1 ;;
  absent) echo "UNAVAILABLE no accessibility bus: stub"; exit 2 ;;
  *) [ "\$1" = text ] && { cat "$tmp/lastframe" 2>/dev/null; exit 0; }
     for n in "\$@"; do last="\$n"; done
     grep -Eiq -- "\$last" "$tmp/lastframe" 2>/dev/null ;;
esac
S
cat >"$tmp/agent_post.py" <<'PY'
import glob, json, os, sys, urllib.request
tmp, kind = sys.argv[1], sys.argv[2]
outs = sorted(glob.glob(tmp + "/out*/scn-*/agent-stub.out"), key=os.path.getmtime)
d = os.path.dirname(outs[-1])
port = [l.split()[1] for l in open(outs[-1]) if l.startswith("PORT ")][0]
key = open(d + "/agent-key.txt").read().strip()
base = "http://127.0.0.1:%s/v1" % port
op = urllib.request.build_opener(urllib.request.ProxyHandler({}))
h = {"Authorization": "Bearer " + key, "Content-Type": "application/json"}
def rd(name, default=None):
    f = tmp + "/" + name
    return open(f).read().strip() if os.path.exists(f) else default
if kind == "pick":
    import re
    m = re.search(r"\^(stub-[a-z-]+)\$", sys.argv[3])
    if m:
        open(tmp + "/agent_model_cur", "w").write(m.group(1))
    elif "(high|" in sys.argv[3] and not rd("agent_effort_off"):
        open(tmp + "/agent_effort", "w").write("high")
    sys.exit(0)
if kind == "models":
    r = urllib.request.Request(base + "/models", headers=h)
else:
    # the model: a forced one (a deliberately wrong app), else the last picked, else stub-free-b; the text: what was typed last
    model = rd("agent_model_force") or rd("agent_model_cur", "stub-free-b")
    text = rd("last_typed") or "agent-ping-" + sys.argv[3]
    body = {"model": model, "messages": [{"role": "user", "content": text}]}
    if rd("agent_effort"):
        body["reasoning_effort"] = rd("agent_effort")
    r = urllib.request.Request(base + "/chat/completions", data=json.dumps(body).encode(), headers=h)
print(op.open(r, timeout=5).status)
PY
w curl <<S
#!/bin/sh
[ -e "$tmp/hs/up" ]
S
w dbus-run-session <<'S'
#!/bin/sh
shift
export DBUS_SESSION_BUS_ADDRESS=unix:path=none
exec "$@"
S
w gnome-keyring-daemon <<'S'
#!/bin/sh
cat >/dev/null
S
w app <<S
#!/bin/sh
echo \$\$ >>"$tmp/app.pids"
echo "first frame rendered"
# app_dies: the app crashes a moment after its first frame (the 06.12 repeat case), the run must record crash-<pid>.txt
[ -f "$tmp/app_dies" ] && { sleep 1; exit 139; }
exec sleep 60
S
# app_start starts a PulseAudio daemon (voice source) when one is on PATH: the suite never starts the host's real
# daemon (it outlived every fake run: 05.12 ~2300 of them, 15 GB), the stub ends by itself
w pulseaudio <<S
#!/bin/sh
echo \$\$ >>"$tmp/pulse.pids"
exec sleep 60
S
w pactl <<'S'
#!/bin/sh
exit 0
S
w sudo <<S
#!/bin/sh
echo "sudo \$*" >>"$ev"
shift 3
exec "\$@"
S
w sleep <<S
#!/bin/sh
# offline pace: this suite runs the whole scenario dozens of times under a 165 s command cap,
# so the scripted pauses run 100x faster; wait bounds stay wall-clock and the step order is unchanged
exec /bin/sleep "\$(awk -v s="\$1" 'BEGIN{printf "%.3f", s * 0.01}')"
S
mkdir -p "$tmp/bundle"; cp "$tmp/bin/app" "$tmp/bundle/barechat"
cat >"$tmp/hs/start.sh" <<S
#!/bin/sh
echo "start.sh" >>"$ev"; [ -n "\$MATRIX_HS_TOKEN_SECRET" ] && echo "start-env secret-set" >>"$ev"
[ -f "$tmp/hs/start_delay" ] && sleep "\$(cat "$tmp/hs/start_delay")"
[ -f "$tmp/hs/start_noanswer" ] || : >"$tmp/hs/up"
[ -f "$tmp/hs/start_rc" ] && exit "\$(cat "$tmp/hs/start_rc")"
exit 0
S
cat >"$tmp/hs/stop.sh" <<S
#!/bin/sh
echo "stop.sh" >>"$ev"; rm -f "$tmp/hs/up"
S
chmod +x "$tmp/hs/"*.sh; : >"$tmp/hs/up"
cat >"$tmp/peer" <<S
#!/bin/sh
echo "peer \$*" >>"$ev"
case "\$1" in
  login) cat >>"$tmp/peer.stdin"; echo "tok-\$2-SECRETTOKEN" >"\$3"; echo "logged in" ;;
  logout) echo "logged out" ;;
  create) if [ -e "$tmp/create_fail" ]; then echo "create failed http=500"; exit 1; fi; echo '!room_x:stub.invalid' ;;
  leave) if [ -e "$tmp/leave_fail" ]; then echo "leave failed bc_lin_fixa http=500"; exit 1; fi; echo "left and forgot" ;;
  enc) echo plain ;;
  joined) echo joined ;;
  decline-old) echo "declined 5" ;;
  wait) echo "found sender=@bc_lin_fixa:stub.invalid" ;;
  ids) if [ -e "$tmp/ids_same" ] || [ \$(( \$(grep -c '^peer ids' "$ev") % 2 )) = 1 ]; then echo "ids=e1,e2"; else echo "ids=e1,e2,e3"; fi ;;
  newmsg) if [ -e "$tmp/next_replaces" ]; then echo "replaces an earlier message (edit event, no event of its own)"; exit 1; fi; echo "new event=e4" ;;
  *) echo sent ;;
esac
S
cat >"$tmp/accounts" <<S
#!/bin/sh
echo "accounts \$1 \$2" >>"$ev"
[ "\$1" = get ] && echo "$SECRET"
exit 0
S
cat >"$tmp/leftover.py" <<S
import os
open("$tmp/tags", "a").write(os.environ.get("LEFTOVER_RUN_TAG", "") + "\n")
print("LEFTOVER: none")
S
chmod +x "$tmp/peer" "$tmp/accounts"
echo 999999 >"$tmp/search_min"
# --- frame fixtures: what each frame of a good run shows ---
f() { printf '%s\n' "$2" >"$tmp/fix/$1"; }
good_fixtures() {
  f 01-start-a "вход в barechat имя пользователя"
  f 02-login-a "чаты поиск комнат"
  f 03-search-a "чаты поиск комнат"
  # the filtered list as on the real stand: the room digits are in the search field, in the
  # '1 комната соответствует' line and in the row title; the Accept button is under the row
  f 03-invite-a "чаты поиск комнат приглашения @ROOM@ 1 комната соответствует @ROOM@ принять отклонить"
  f 04-list-a "чаты поиск комнат @ROOM@ 1 комната соответствует @ROOM@ принять"
  f 05-chat-a "@ROOM@ эта комната не защищена сквозным шифрованием"$'\n'"сообщение..."
  f 06-chat-room-state "@ROOM@ эта комната не защищена сквозным шифрованием"$'\n'"сообщение..."
  f typed-a_to_b "сообщение hello-from-a-@RUN@"
  f 07-b-to-a "hello-from-b-@RUN@ сообщение"
  f 08-a-to-b "hello-from-a-@RUN@ сообщение"
  f typed-edit_send "сообщение to-edit-@RUN@"
  f 08c-edit-typed "сообщение to-edit-@RUN@ v1"
  f 08d-edit-a "to-edit-@RUN@ v1 сообщение"
  f typed-next_after_edit "сообщение after-edit-@RUN@"
  f 08e-next-a "to-edit-@RUN@ v1 after-edit-@RUN@ сообщение"
  f 09-restart-a "чаты поиск комнат @ROOM@"
  f 10-restart-chat "hello-from-a-@RUN@ hello-from-b-@RUN@ сообщение"
  f 11-net-down "нет сети поиск комнат"
  f 12-net-up "@ROOM@ hello-from-b-@RUN@ hello-from-a-@RUN@"$'\n'"сообщение..."
  f typed-send_after "сообщение after-outage-a-@RUN@"
  f 13-send-after "after-outage-a-@RUN@ сообщение"
  f 14-recv-after "after-outage-b-@RUN@ сообщение"
}
# media steps are on unless WL_MEDIA=0: the stubbed runs switch them off; media_env overrides that
media_env=(WL_MEDIA=0)
# agent chat steps are on unless WL_AGENT=0: the older runs switch them off; agent_env switches them on (and sets the free-model hook)
agent_env=(WL_AGENT=0)
run_scn() { # run_scn <outdir> [scenario-path]: the scenario with all stubs on PATH; prints its last line
  [ "$skip" = 1 ] && return 0   # section not selected in this shard
  env -u WL_MEDIA -u WL_AGENT -u WL_AGENT_KEYS_FILE -u WL_AGENT_FREE_SPEC "${media_env[@]}" "${agent_env[@]}" PATH="$tmp/bin:$PATH" WL_BUNDLE="$tmp/bundle" WL_HS_DIR="$tmp/hs" WL_HS_URL=http://stub.invalid:1 WL_SERVER_NAME=stub.invalid \
    WL_ACCOUNTS="$tmp/acc" WL_OUT="$1" STAND_WL_PARENT=parent STAND_WL_CONF="$tmp/conf" \
    WL_RUN_ID=$RUN WL_USER_A=fixa WL_USER_B=fixb WL_PEER_CMD="$tmp/peer" WL_ACCOUNTS_CMD="$tmp/accounts" WL_LEFTOVER_CHECK="$tmp/leftover.py" \
    WL_SEMANTICS_CMD="$tmp/bin/sem" WL_WAIT_PCT=4 WL_NET_WAIT=3 STAND_WL_SWAY_WAIT=5 STAND_WL_SETTLE=0 bash "${2:-$scn}" 2>>"$tmp/stderr" | tail -1
}
n=0; bad=""
# Sharding (tool/linux/test_wl_scenario_par.sh): WL_TEST_SECTIONS="1-5,9" runs only those sections (counted by position
# of the `sec` call before each `# ---- ` marker, 1..N); unset = every section, the serial run. In a section that is not
# selected every setup line still runs (the functions and files the later sections use), but `t` only counts the case and
# run_scn / the stub runners return at once. A shard prints SHARD lines instead of the TEST line.
secn=0; skip=0; ran=0; sec_times=""
sec() {
  secn=$((secn + 1))
  [ -n "${sec_t0:-}" ] && sec_times="$sec_times $((secn - 1)):$((SECONDS - sec_t0))"; sec_t0=$SECONDS
  [ -z "${WL_TEST_SECTIONS:-}" ] && { skip=0; return 0; }
  local spec a b; skip=1
  for spec in ${WL_TEST_SECTIONS//,/ }; do
    a="${spec%-*}"; b="${spec#*-}"
    if { [ "$secn" -ge "$a" ] && [ "$secn" -le "$b" ]; } 2>/dev/null; then skip=0; fi
  done
  return 0
}
t() { local name="$1"; shift; n=$((n + 1)); [ "$skip" = 1 ] && return 0; ran=$((ran + 1)); "$@" >/dev/null 2>&1 || bad="$bad $name"; }
fin() {
  if [ -n "${WL_TEST_SECTIONS:-}" ]; then
    sec_times="$sec_times $secn:$((SECONDS - sec_t0))"
    echo "SHARD: sections=$WL_TEST_SECTIONS marks=$secn ran=$ran total=$n bad=$(echo $bad | tr ' ' ',') secs=$(echo $sec_times)"
    [ -z "$bad" ] && exit 0; exit 1
  fi
  if [ -z "$bad" ]; then echo "TEST: OK $n/$n"; exit 0; fi; echo "TEST: FAIL $(echo $bad | wc -w) of $n:$bad"; exit 1; }
alive() { local p; for p in $(cat "$1" 2>/dev/null); do kill -0 "$p" 2>/dev/null && return 0; done; return 1; }
none_alive() { [ -s "$1" ] && ! alive "$1"; }

sec; # ---- 1: a good run ----
good_fixtures
last1="$(run_scn "$tmp/out1")"
table1="$(ls -d "$tmp"/out1/scn-*/steps.tsv 2>/dev/null | head -1)"
[ -n "${WL_TEST_DEBUG:-}" ] && { echo "last1=$last1" >&2; cat "$table1" >&2; tail -5 "$tmp/stderr" >&2; }
t ok_line test "${last1%% table=*}" = "SCENARIO: OK steps=15"
t table_exists test -s "${table1:-none}"
# no login in a published table or log: the a_to_b / send_after notes carry the sender the server reported
t a_to_b_note_has_no_login bash -c '! grep -q "bc_lin_fixa" "$0" && grep -P "^a_to_b\t" "$0" | grep -q "<login>"' "$table1"
t no_login_in_table_or_log bash -c '! grep -rqE "bc_lin_fix|fixa|fixb" "$0" "$(dirname "$0")/scenario.log"' "$table1"
t checker_got_run_tag bash -c 'test "$(grep -c "^wl-" "$0")" = 2 && test "$(sort -u "$0" | wc -l)" = 1' "$tmp/tags"
order="$(cut -f1 "$table1" | tr '\n' ' ')"
t block_order test "$order" = "leftover_start start_a login_a invite_a join_a room_state b_to_a a_to_b edit next_after_edit restart_a restart_chat net_down net_up send_after recv_after leftover_end "
t every_row_ok bash -c '! cut -f2 "$0" | grep -qv OK' "$table1"
t frames_distinct bash -c 'test "$(cut -f3 "$0" | grep . | sort | uniq | wc -l)" = "$(cut -f3 "$0" | grep -c .)"' "$table1"
t stop_then_start bash -c 'grep -n "^stop.sh\|^start.sh" "$0" | cut -d: -f2 | tr "\n" " " | grep -q "^stop.sh start.sh $"' "$ev"
t server_up_after test -e "$tmp/hs/up"
t sway_gone none_alive "$tmp/sway.pids"
t app_gone none_alive "$tmp/app.pids"
t restarted_app_twice test "$(wc -l <"$tmp/app.pids")" = 2
# secrets: never in an argv (stubs log every argv), only on stdin
t secret_not_in_argv bash -c '! grep -q "$0" "$1"' "$SECRET" "$ev"
t secret_on_stdin grep -q "$SECRET" "$tmp/stdin"
# the pair is fixed and pre-existing: no register verb may ever reach the accounts script, and the named pair is the one used
t no_register_verb bash -c '! grep -q "^accounts register" "$0"' "$ev"
t fixed_pair_used bash -c 'grep -q "^accounts get fixa" "$0" && grep -q "^accounts get fixb" "$0"' "$ev"

t room_per_run grep -q "^peer create .* scn-$RUN " "$ev"
t peer_password_stdin grep -q "$SECRET" "$tmp/peer.stdin"
t no_secret_in_table bash -c '! grep -rq "$0" "$1"' "$SECRET" "$tmp/out1"
click_xs="$(grep -o 'cursor set [0-9]* ' "$ev" | cut -d' ' -f3 | tr '\n' ' ')"
# every app element is acted on through the semantics reader (act), never by a pointer move
t no_pointer_move_in_a_run test -z "$click_xs"
t join_accepts_through_semantics bash -c 'grep -q "^sem act --regex --pid [0-9]* ^(accept|принять)\\\\b$" "$0"' "$ev"
t open_acts_on_the_room_row bash -c 'grep -q "^sem act --regex --pid [0-9]* scn-'"$RUN"'$" "$0"' "$ev"
t typed_a_message grep -q "hello-from-a-$RUN" "$tmp/stdin"
# tokens: none left in the run dir, each logged-in session logged out, no token text in the run dir
tok_clean() { # tok_clean <outdir> <ev>: no .tok* file, no token text, a logout per login on a token path that is gone
  local o="$1" e="$2" f
  [ -z "$(find "$o" -name '.tok*' 2>/dev/null)" ] || return 1
  ! grep -rq SECRETTOKEN "$o" || return 1
  [ "$(grep -c '^peer login ' "$e")" -ge 1 ] && [ "$(grep -c '^peer logout ' "$e")" = "$(grep -c '^peer login ' "$e")" ] || return 1
  for f in $(grep '^peer logout ' "$e" | cut -d' ' -f3); do [ ! -e "$f" ] || return 1; done
}
t tokens_cleaned_after_pass tok_clean "$tmp/out1" "$ev"
t logout_for_both_tokens test "$(grep -c '^peer logout ' "$ev")" = 2
sec; # ---- 2: dies in the middle (the restarted app never shows the list) ----
: >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
f 09-restart-a "вход в barechat имя пользователя"
last2="$(run_scn "$tmp/out2")"
t fail_line_names_step test "${last2%% table=*}" = "SCENARIO: FAIL step=restart_a"
t fail_row_in_table bash -c 'tail -1 "$0" | cut -f1,2 | grep -qx "restart_a	FAIL"' "$(ls -d "$tmp"/out2/scn-*/steps.tsv | head -1)"
t trap_swept_sway none_alive "$tmp/sway.pids"
t trap_swept_app none_alive "$tmp/app.pids"
t no_stop_before_failure bash -c '! grep -q "^stop.sh" "$0"' "$ev"
t tokens_cleaned_after_fail tok_clean "$tmp/out2" "$ev"
t logout_for_both_tokens_on_fail test "$(grep -c '^peer logout ' "$ev")" = 2
sec; # ---- 2b: the room is missing from the first frame after the restart and shows in a later one ----
good_fixtures; rm -f "$tmp"/fix/*.seen "$tmp"/fix/*.late; : >"$ev"
f 09-restart-a "чаты поиск комнат"; f 09-restart-a.late "чаты поиск комнат @ROOM@"
last2b="$(run_scn "$tmp/out2b")"; tbl2b="$(ls -d "$tmp"/out2b/scn-*/steps.tsv | head -1)"
t late_room_passes test "${last2b%% *}" = "SCENARIO:" -a "$(printf '%s' "$last2b" | grep -c 'FAIL')" = 0
t late_room_delay_in_note bash -c 'grep -Eq "^restart_a	OK.*(room shown after [0-9][0-9]*s|room shown on the first frame), found through search" "$0"' "$tbl2b"
sec; # ---- 2c: the room never shows: fail only after the wait, naming the step ----
good_fixtures; rm -f "$tmp"/fix/*.seen "$tmp"/fix/*.late; : >"$ev"
f 09-restart-a "чаты поиск комнат"
last2c="$(run_scn "$tmp/out2c")"
t absent_room_fails test "${last2c%% table=*}" = "SCENARIO: FAIL step=restart_a"
t absent_room_reason bash -c 'grep -q "^restart_a	FAIL.*not shown within [1-9][0-9]*s" "$0"' "$(ls -d "$tmp"/out2c/scn-*/steps.tsv | head -1)"
good_fixtures; rm -f "$tmp"/fix/*.seen "$tmp"/fix/*.late
sec; # ---- 2d: the room is below unread rooms and shows only after typing into the search field ----
good_fixtures; rm -f "$tmp"/fix/*.seen "$tmp"/fix/*.late "$tmp"/fix/*.search; : >"$ev"; base2d="$(grep -o -F "$ROOM" "$tmp/stdin" 2>/dev/null | wc -l)"; echo $((base2d + 2)) >"$tmp/search_min"
f 09-restart-a "чаты поиск комнат scn-0001 scn-0002"; f 09-restart-a.search "чаты поиск комнат @ROOM@"
last2d="$(run_scn "$tmp/out2d")"; tbl2d="$(ls -d "$tmp"/out2d/scn-*/steps.tsv | head -1)"
t search_only_room_passes test "${last2d%% table=*}" = "SCENARIO: OK steps=15"
t search_only_room_note bash -c 'grep -q "^restart_a	OK.*found through search" "$0"' "$tbl2d"
t search_types_room_after_restart test "$(grep -o -F "$ROOM" "$tmp/stdin" | wc -l)" -ge $((base2d + 2))
rm -f "$tmp"/fix/*.search; echo 999999 >"$tmp/search_min"
good_fixtures
sec; # ---- 3: dies while the server is down: it must be started again ----
good_fixtures; f 11-net-down "ничего не показано"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last3="$(run_scn "$tmp/out3")"
t fail3_line test "${last3%% table=*}" = "SCENARIO: FAIL step=net_down"
t server_restored_by_trap test -e "$tmp/hs/up"
t start_called_after_stop bash -c 'grep -n "^stop.sh\|^start.sh" "$0" | cut -d: -f2 | tr "\n" " " | grep -q "^stop.sh start.sh $"' "$ev"
sec; # ---- 4: a frame that does not show the state is not a pass ----
good_fixtures; f 12-net-up "нет сети поиск комнат"; : >"$ev"
last4="$(run_scn "$tmp/out4")"
t fail4_net_up test "${last4%% table=*}" = "SCENARIO: FAIL step=net_up"
# a frame that is neither the chat nor the list (blank, no marker) is not a pass either
good_fixtures; f 12-net-up "ничего не показано"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last4b="$(run_scn "$tmp/out4b")"
t fail4b_net_up_blank test "${last4b%% table=*}" = "SCENARIO: FAIL step=net_up"
sec; # ---- 4c: room_state / net_down / net_up read the accessibility tree: hit goes on, miss fails with the reason in the
# steps table, an unavailable tree fails with "accessibility tree unavailable"; no frame helper is ever called ----
tbl_of() { ls -dt "$tmp/$1"/scn-*/steps.tsv 2>/dev/null | head -1; }
down_nth() { printf '%s\n' "$1" >"$tmp/sem_down_nth"; : >"$tmp/sem_down_hits"; }
clean_run() { good_fixtures; rm -f "$tmp"/fix/*.seen "$tmp"/fix/*.late "$tmp/sem_mode" "$tmp/act_mode" "$tmp/sem_down_nth" "$tmp/sem_down_hits" "$tmp/acc_has_miss" "$tmp/acc_has_hits" "$tmp/act_miss_accept" "$tmp/agent_model_cur" "$tmp/agent_model_force" "$tmp/agent_effort" "$tmp/agent_effort_off" "$tmp/last_typed"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"; }
# the good run above already asked for the banner, the offline text and the back-online text
t room_state_asked_the_tree_for_the_banner grep -q '^sem has --regex --pid [0-9]* (this room is not end-to-end encrypted|эта комната не защищена сквозным шифрованием)$' "$tmp/sem.calls"
t tree_hit_good_run_passes_room_state_net_down_net_up bash -c 'grep -q "^room_state	OK" "$0" && grep -q "^net_down	OK.*app shows: нет сети" "$0" && grep -q "^net_up	OK" "$0"' "$table1"
# room_state: the plain room's notice is not in the tree
clean_run; f 06-chat-room-state "@ROOM@"$'\n'"сообщение..."
last4c="$(run_scn "$tmp/out4c")"
t room_state_tree_miss_fails_step test "${last4c%% table=*}" = "SCENARIO: FAIL step=room_state"
t room_state_tree_miss_reason_in_steps bash -c 'grep -q "^room_state	FAIL.*the accessibility tree has no «room is not end-to-end encrypted» notice" "$0"' "$(tbl_of out4c)"
# room_state: no tree at all
clean_run; down_nth "не защищена сквозным:1"
last4d="$(run_scn "$tmp/out4d")"
t room_state_tree_down_fails_step test "${last4d%% table=*}" = "SCENARIO: FAIL step=room_state"
t room_state_tree_down_reason_in_steps bash -c 'grep -q "^room_state	FAIL.*accessibility tree unavailable (rc 2)" "$0"' "$(tbl_of out4d)"
# net_down: the offline text is not in the tree (case 3 above) names the step; here the reason, and the tree-down case
clean_run; f 11-net-down "ничего не показано"
last4e="$(run_scn "$tmp/out4e")"
t net_down_tree_miss_fails_step test "${last4e%% table=*}" = "SCENARIO: FAIL step=net_down"
t net_down_tree_miss_reason_in_steps bash -c 'grep -q "^net_down	FAIL.*app shows a no-network state" "$0"' "$(tbl_of out4e)"
clean_run; down_nth "no connection:1"
last4f="$(run_scn "$tmp/out4f")"
t net_down_tree_down_fails_step test "${last4f%% table=*}" = "SCENARIO: FAIL step=net_down"
t net_down_tree_down_reason_in_steps bash -c 'grep -q "^net_down	FAIL.*accessibility tree unavailable (rc 2)" "$0"' "$(tbl_of out4f)"
t server_restored_after_net_down_tree_down test -e "$tmp/hs/up"
# net_up: the offline text is still in the tree
clean_run; f 12-net-up "нет сети поиск комнат"
last4g="$(run_scn "$tmp/out4g")"
t net_up_tree_still_offline_fails_step test "${last4g%% table=*}" = "SCENARIO: FAIL step=net_up"
t net_up_tree_still_offline_reason_in_steps bash -c 'grep -q "^net_up	FAIL.*app back to the synchronized state" "$0"' "$(tbl_of out4g)"
# net_up: neither offline nor the chat/list text (a blank tree) is not back either
clean_run; f 12-net-up "ничего не показано"
last4h="$(run_scn "$tmp/out4h")"
t net_up_tree_blank_fails_step test "${last4h%% table=*}" = "SCENARIO: FAIL step=net_up"
t net_up_tree_blank_reason_in_steps bash -c 'grep -q "^net_up	FAIL.*app back to the synchronized state" "$0"' "$(tbl_of out4h)"
# net_up: the tree is gone (the second offline read; the first one is net_down's)
clean_run; down_nth "no connection:2"
last4i="$(run_scn "$tmp/out4i")"
t net_up_tree_down_fails_step test "${last4i%% table=*}" = "SCENARIO: FAIL step=net_up"
t net_up_tree_down_reason_in_steps bash -c 'grep -q "^net_up	FAIL.*accessibility tree unavailable (rc 2)" "$0"' "$(tbl_of out4i)"
# room_state, encrypted room: the notice must NOT be in the tree (the block cut out of the scenario, run on its own)
sed -n '/^banner_re=/,/^esac$/p' "$scn" >"$tmp/rs_block.sh"
rs_run() { # rs_run <enc> <tree text>: prints "ok" or "FAIL <reason>"
  ( cd "$tmp" && printf '%s\n' "$2" >"$tmp/lastframe"; rm -f "$tmp/sem_mode" "$tmp/sem_down_nth" "$tmp/sem_down_hits"
    [ -n "${RS_DOWN:-}" ] && { printf 'не защищена сквозным:1\n' >"$tmp/sem_down_nth"; : >"$tmp/sem_down_hits"; }
    export WL_SEMANTICS_CMD="$tmp/bin/sem" STAND_WL_RUN="$tmp/run_rs"; mkdir -p "$STAND_WL_RUN"
    enc="$1"; WL_GATES=1; src=0
    fail() { echo "FAIL $1: $2"; exit 0; }
    shot() { :; }; sleep() { :; }; say() { :; }
    wait_text() { sem_has "$3" && return 0; return 1; }
    sed -n '/^sem_has() {/,/^}/p' "$scn" >"$tmp/rs_fn.sh"
    # shellcheck source=/dev/null
    . "$tmp/rs_fn.sh"; . "$tmp/rs_block.sh"; echo ok )
}
t room_state_encrypted_tree_without_notice_passes test "$(rs_run encrypted 'сообщение...')" = ok
t room_state_encrypted_tree_with_notice_fails test "$(rs_run encrypted 'эта комната не защищена сквозным шифрованием')" = "FAIL room_state: server says encrypted but the accessibility tree has the notice that the room is not encrypted"
t room_state_encrypted_tree_down_fails_with_phrase test -n "$(RS_DOWN=1 rs_run encrypted x | grep -F "FAIL room_state: accessibility tree unavailable (rc 2)")"
rm -f "$tmp/sem_down_nth" "$tmp/sem_down_hits"
# no frame reader ran in any of these runs
t no_frame_helper_called_tree_group test ! -s "$tmp/frames_called"
clean_run
[ "${WL_TEST_STOP_AFTER:-}" = tree ] && fin

sec; # ---- 5: with a token secret file the server is restarted with it, secret only inside the shell ----
good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
printf 'TokSecretValue77' >"$tmp/tokfile"
last5="$(WL_HS_TOKEN_SECRET_FILE="$tmp/tokfile" WL_HS_USER=nobodyx run_scn "$tmp/out5")"
t secret_run_ok test "${last5%% table=*}" = "SCENARIO: OK steps=15"
t secret_restart_first bash -c 'grep -n "^stop.sh\|^start.sh" "$0" | cut -d: -f2 | tr "\n" " " | grep -q "^stop.sh start.sh stop.sh start.sh $"' "$ev"
t secret_exported_to_start test "$(grep -c "^start-env secret-set" "$ev")" = 2
t secret_value_not_in_argv bash -c '! grep -q "$0" "$1"' TokSecretValue77 "$ev"
t secret_row_in_table grep -q "^server_secret	OK" "$(ls -d "$tmp"/out5/scn-*/steps.tsv | head -1)"
sec; # ---- 6: the server is down before the run: the scenario starts it itself and passes ----
good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids" "$tmp/hs/up"
last6="$(run_scn "$tmp/out6")"
t selfstart_run_ok test "${last6%% table=*}" = "SCENARIO: OK steps=15"
t selfstart_first_event bash -c 'grep "^stop.sh\|^start.sh" "$0" | head -1 | grep -qx "start.sh"' "$ev"
t selfstart_server_left_up test -e "$tmp/hs/up"
sec; # ---- 6b: start.sh gave up (nonzero rc) while the server was still starting: not a failed run ----
good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids" "$tmp/hs/up" "$tmp/hs/start_noanswer"; echo 2 >"$tmp/hs/start_delay"; echo 1 >"$tmp/hs/start_rc"
last6b="$(run_scn "$tmp/out6b")"; tbl6b="$(ls -d "$tmp"/out6b/scn-*/steps.tsv 2>/dev/null | head -1)"
t slowstart_run_ok test "${last6b%% table=*}" = "SCENARIO: OK steps=15"
t slowstart_no_server_fail bash -c '! grep -q "^server	FAIL" "$0"' "${tbl6b:-none}"
rm -f "$tmp/hs/start_delay" "$tmp/hs/start_rc"
sec; # ---- 6c: start.sh rc nonzero and the server never answers: the failure names rc and state ----
good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids" "$tmp/hs/up" "$tmp/hs/start_delay"; echo 1 >"$tmp/hs/start_rc"; : >"$tmp/hs/start_noanswer"
last6c="$(run_scn "$tmp/out6c")"; tbl6c="$(ls -d "$tmp"/out6c/scn-*/steps.tsv 2>/dev/null | head -1)"
t neverup_fails_server test "${last6c%% table=*}" = "SCENARIO: FAIL step=server"
t neverup_reason_has_rc bash -c 'grep -q "^server	FAIL.*start.sh rc=1" "$0"' "${tbl6c:-none}"
t neverup_reason_has_state bash -c 'grep -q "^server	FAIL.*answers=no" "$0"' "${tbl6c:-none}"
rm -f "$tmp/hs/start_rc" "$tmp/hs/start_noanswer"

sec; # ---- 7: a leftover invite from an earlier run is not this run's invite ----
good_fixtures; f 03-invite-a "чаты поиск комнат приглашения требуют вашего внимания lite-654321 принять"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last7="$(run_scn "$tmp/out7")"
t foreign_invite_fails_invite_a test "${last7%% table=*}" = "SCENARIO: FAIL step=invite_a"
t foreign_invite_reason_named bash -c 'grep -q "^invite_a	FAIL.*foreign invites" "$0"' "$(ls -d "$tmp"/out7/scn-*/steps.tsv | head -1)"
good_fixtures; f 03-invite-a "чаты поиск комнат приглашения требуют вашего внимания lite-654321 @ROOM@ принять"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last7b="$(run_scn "$tmp/out7b")"
t own_invite_among_foreign_passes test "${last7b%% table=*}" = "SCENARIO: OK steps=15"

sec; # ---- 8: a room name whose Latin prefix is spelled in Cyrillic letters: the run's digits decide ----
cyr_row() { printf 'чаты поиск комнат приглашения требуют вашего внимания $сп-%s принять' "$1"; }
good_fixtures; f 03-invite-a "$(cyr_row $RUN)"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last8="$(run_scn "$tmp/out8")"
t cyrillic_prefix_own_digits_pass test "${last8%% table=*}" = "SCENARIO: OK steps=15"
good_fixtures; f 03-invite-a "$(cyr_row 654321)"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last8b="$(run_scn "$tmp/out8b")"
t cyrillic_prefix_foreign_digits_fail test "${last8b%% table=*}" = "SCENARIO: FAIL step=invite_a"
good_fixtures; f 03-invite-a "$(cyr_row 1${RUN}7)"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last8c="$(run_scn "$tmp/out8c")"
t digits_inside_longer_number_fail test "${last8c%% table=*}" = "SCENARIO: FAIL step=invite_a"
sec; # ---- 9: A's leftover scn-/lite- invites are declined before B creates the room ----
good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last9="$(run_scn "$tmp/out9")"
t decline_called_with_own_room bash -c 'grep -q "^peer decline-old .*/a scn-'"$RUN"'$" "$0"' "$ev"
t decline_before_create bash -c 'grep -n "^peer decline-old\|^peer create" "$0" | cut -d: -f2 | cut -d" " -f2 | tr "\n" " " | grep -q "^decline-old create $"' "$ev"
t decline_count_in_note bash -c 'grep -q "^invite_a	OK.*leftover invites of A: declined 5" "$0"' "$(ls -d "$tmp"/out9/scn-*/steps.tsv | head -1)"

sec; # ---- 10: the run's room is found through the app's search field, not the first viewport ----
t search_types_run_room bash -c 'grep -q "scn-'"$RUN"'" "$0"' "$tmp/stdin"
t search_acts_on_field_before_invite_wait bash -c 'grep -Eiq "^sem act --regex --pid [0-9]* \(search rooms\|поиск комнат\)$" "$0" && ! grep -q "^sem act --id " "$0"' "$ev"   # Linux ATK has no ids: by name
sec; # ---- 11: decline-old against a stub homeserver: the reported count is real and a survivor is a failure ----
cat >"$tmp/hs11.py" <<'S'
import http.server, json, sys
mode = sys.argv[2]
left = set()
inv = {"!o1:x": "scn-111", "!o2:x": "lite-222", "!k:x": "scn-keep", "!f:x": "other-room"}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _send(self, js):
        b = json.dumps(js).encode(); self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        out = {}
        for r, n in inv.items():
            if r in left: continue
            out[r] = {"invite_state": {"events": [{"type": "m.room.name", "content": {"name": n}}]}}
        self._send({"rooms": {"invite": out}})
    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0)); self.rfile.read(n)
        if mode == "ok":
            left.add(self.path.split("/rooms/")[1].split("/")[0].replace("%21", "!").replace("%3A", ":"))
        self._send({})
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
S
echo tok >"$tmp/tok11"
for m in ok stuck; do
  p11=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  python3 "$tmp/hs11.py" "$p11" $m & srv11=$!; sleep 1
  eval "r11_$m=\"\$(WL_HS_URL=http://127.0.0.1:$p11 python3 "$dir/wl_peer.py" decline-old "$tmp/tok11" scn-keep 2>&1)\"; rc11_$m=\$?"
  kill $srv11; wait $srv11 2>/dev/null
done
t decline_real_count_ok bash -c 'echo "$0" | grep -q "^declined 2"' "$r11_ok"
t decline_ok_reports_none_remaining bash -c 'echo "$0" | grep -q "remaining 0"' "$r11_ok"
t decline_survivor_fails bash -c '[ "$0" != 0 ]' "$rc11_stuck"
t decline_survivor_named bash -c 'echo "$0" | grep -q "still pending"' "$r11_stuck"

sec; # ---- 12: the composer hint is not in the tree text; the unique message text is the proof ----
good_fixtures
f 07-b-to-a "hello-from-b-@RUN@ 1 сообщ."
f 10-restart-chat "hello-from-a-@RUN@ hello-from-b-@RUN@ 2 сообщ."
f 14-recv-after "after-outage-b-@RUN@ 3 сообщ."
: >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last12="$(run_scn "$tmp/out12")"
t no_hint_in_tree_still_passes test "${last12%% table=*}" = "SCENARIO: OK steps=15"
# and a frame without the message is still not a pass, hint or no hint
good_fixtures; f 07-b-to-a "сообщение"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last12b="$(run_scn "$tmp/out12b")"
t no_message_fails_b_to_a test "${last12b%% table=*}" = "SCENARIO: FAIL step=b_to_a"

sec; # ---- 13: a retry of the sign-in types the password only while the login form is proven on screen ----
good_fixtures; f 02-login-a "чаты сообщение"; : >"$ev"; rm -f "$tmp/stdin" "$tmp/sway.pids" "$tmp/app.pids"
last13="$(run_scn "$tmp/out13")"
t retry_gone_form_fails_login_a test "${last13%% table=*}" = "SCENARIO: FAIL step=login_a"
t retry_gone_form_message bash -c 'grep -q "^login_a	FAIL.*sign-in left the login form but the chat list is not shown" "$0"' "$(ls -d "$tmp"/out13/scn-*/steps.tsv | head -1)"
t retry_gone_form_password_once test "$(grep -o -F "$SECRET" "$tmp/stdin" | wc -l)" = 1
good_fixtures; f 02-login-a "вход в barechat имя пользователя"; f 02-login-a-retry2 "вход в barechat имя пользователя"; f 02-login-a-retry3 "вход в barechat имя пользователя"; : >"$ev"; rm -f "$tmp/stdin" "$tmp/sway.pids" "$tmp/app.pids"
last13b="$(run_scn "$tmp/out13b")"
t retry_form_shown_retypes test "$(grep -o -F "$SECRET" "$tmp/stdin" | wc -l)" = 3
t retry_form_shown_old_message bash -c 'grep -q "^login_a	FAIL.*chat list shown after sign-in" "$0"' "$(ls -d "$tmp"/out13b/scn-*/steps.tsv | head -1)"
good_fixtures; rm -f "$tmp/stdin"

sec; # ---- 14: the chat opens later than the wait after the tap: the next list frame already shows it ----
good_fixtures; f 04-list-a "@ROOM@ эта комната не защищена сквозным шифрованием"$'\n'"сообщение..."; f 05-chat-a "чаты поиск комнат @ROOM@ 1 комната соответствует @ROOM@"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last14="$(run_scn "$tmp/out14")"
t late_chat_not_failed_at_open_a test "$(printf '%s' "$last14" | grep -c 'step=open_a')" = 0
t late_chat_row_ok bash -c '! grep -q "^open_a	FAIL" "$0"' "$(ls -d "$tmp"/out14/scn-*/steps.tsv | head -1)"
good_fixtures

sec; # ---- 15: each side leaves and forgets the run's own room, on a pass, on a failure, and a cleanup error never changes the verdict ----
good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids" "$tmp/leave_fail" "$tmp/create_fail"
last15="$(run_scn "$tmp/out15")"; dir15="$(ls -d "$tmp"/out15/scn-* | head -1)"
t leave_pass_verdict test "${last15%% table=*}" = "SCENARIO: OK steps=15"
t leave_pass_both_sides test "$(grep -c '^peer leave ' "$ev")" = 2
t leave_only_the_run_room bash -c '! grep "^peer leave " "$0" | grep -qv " !room_x:stub.invalid$"' "$ev"
t leave_before_logout bash -c 'grep -n "^peer leave\|^peer logout" "$0" | cut -d: -f2 | cut -d" " -f2 | tr "\n" " " | grep -q "^leave leave logout logout $"' "$ev"
t leave_row_recorded grep -q "^room_cleanup	OK" "$dir15/cleanup.tsv"
t leave_row_not_in_steps_table bash -c '! grep -q room_cleanup "$0"' "$dir15/steps.tsv"
: >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"; f 09-restart-a "вход в barechat имя пользователя"
last15b="$(run_scn "$tmp/out15b")"
t leave_fail_run_verdict test "${last15b%% table=*}" = "SCENARIO: FAIL step=restart_a"
t leave_fail_run_both_sides test "$(grep -c '^peer leave ' "$ev")" = 2
good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"; : >"$tmp/leave_fail"
last15c="$(run_scn "$tmp/out15c")"; dir15c="$(ls -d "$tmp"/out15c/scn-* | head -1)"
t leave_error_keeps_verdict test "${last15c%% table=*}" = "SCENARIO: OK steps=15"
t leave_error_row_fail grep -q "^room_cleanup	FAIL" "$dir15c/cleanup.tsv"
t leave_error_logged_in_log grep -q "cleanup: room not fully left" "$dir15c/scenario.log"
t leave_error_masks_logins bash -c '! grep -rq "bc_lin_fixa" "$0" && grep -q "<L>" "$0/cleanup.tsv"' "$dir15c"
t leave_error_no_token_text bash -c '! grep -rq SECRETTOKEN "$0"' "$dir15c"
rm -f "$tmp/leave_fail"; good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"; : >"$tmp/create_fail"
last15d="$(run_scn "$tmp/out15d")"; rm -f "$tmp/create_fail"
t no_room_recorded_no_leave bash -c '[ "$(grep -c "^peer leave " "$0")" = 0 ]' "$ev"
t no_room_recorded_verdict test "${last15d%% table=*}" = "SCENARIO: FAIL step=b_room"

sec; # ---- 16: --list-stale is read only: only GETs plus the sign-in and sign-out, names masked, no password in the output ----
cat >"$tmp/hs16.py" <<'S'
import http.server, json, sys
log = sys.argv[2]
rooms = {"!a:x": "scn-111111", "!b:x": "scen-222222", "!c:x": "family chat"}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _send(self, js):
        b = json.dumps(js).encode(); self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def _note(self):
        open(log, "a").write("%s %s\n" % (self.command, self.path))
    def do_GET(self):
        self._note()
        if self.path.endswith("/joined_rooms"): return self._send({"joined_rooms": list(rooms)})
        rid = self.path.split("/rooms/")[1].split("/")[0].replace("%21", "!").replace("%3A", ":") if "/rooms/" in self.path else ""
        if self.path.endswith("/state"): return self._send([{"type": "m.room.name", "content": {"name": rooms[rid]}}])
        return self._send({"chunk": [{"origin_server_ts": 1790000000000}]})
    def do_POST(self):
        self._note(); n = int(self.headers.get("Content-Length", 0)); self.rfile.read(n)
        self._send({"access_token": "tok-SECRETTOKEN"} if self.path.endswith("/login") else {})
    do_PUT = do_DELETE = do_POST
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
S
p16=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
: >"$tmp/hs16.log"; python3 "$tmp/hs16.py" "$p16" "$tmp/hs16.log" & srv16=$!; sleep 1
out16="$(PATH="$tmp/bin:$PATH" WL_HS_URL=http://127.0.0.1:$p16 WL_USER_A=fixa WL_USER_B=fixb WL_PASS_A=pwA-Sekret16 WL_PASS_B=pwB-Sekret16 bash "$scn" --list-stale 2>&1)"; rc16=$?
kill $srv16; wait $srv16 2>/dev/null
t list_stale_rc0 test "$rc16" = 0
t list_stale_names_scn_and_scen bash -c 'echo "$0" | grep -q "A scn-111111 last_event=20" && echo "$0" | grep -q "B scen-222222 last_event=20"' "$out16"
t list_stale_skips_other_names bash -c '! echo "$0" | grep -q "family"' "$out16"
t list_stale_no_mutation bash -c '! grep -qE "^(PUT|DELETE|POST .*/(leave|forget|redact|send|createRoom|join|invite))" "$0"' "$tmp/hs16.log"
t list_stale_only_gets_and_session bash -c 'grep -q "^GET " "$0" && ! grep "^POST " "$0" | grep -qvE "/(login|logout)$"' "$tmp/hs16.log"
t list_stale_no_secret_or_login bash -c '! echo "$0" | grep -qE "Sekret16|SECRETTOKEN|bc_lin_"' "$out16"

sec; # ---- 17: the list appears only after the first attempt's wait: the retry check sees the list, not the form ----
good_fixtures; rm -f "$tmp"/fix/02-login-a-retry*; f 02-login-a "чаты сообщение"; f 02-login-a-retry2 "чаты поиск комнат"; : >"$ev"; rm -f "$tmp/stdin" "$tmp/sway.pids" "$tmp/app.pids"
last17="$(run_scn "$tmp/out17")"
t retry_sees_list_not_failed_at_login_a test "$(printf '%s' "$last17" | grep -c 'step=login_a')" = 0
t retry_sees_list_step_ok_with_delay bash -c 'grep -q "^login_a	OK.*chat list after sign-in; shown after [0-9]*s" "$0"' "$(ls -d "$tmp"/out17/scn-*/steps.tsv | head -1)"
t retry_sees_list_password_once test "$(grep -o -F "$SECRET" "$tmp/stdin" | wc -l)" = 1
good_fixtures; rm -f "$tmp"/fix/02-login-a-retry*; f 02-login-a "чаты сообщение"; : >"$ev"; rm -f "$tmp/stdin" "$tmp/sway.pids" "$tmp/app.pids"
last17b="$(run_scn "$tmp/out17b")"
t retry_sees_neither_fails_login_a test "${last17b%% table=*}" = "SCENARIO: FAIL step=login_a"
t retry_sees_neither_new_message bash -c 'grep -q "^login_a	FAIL.*neither the login form nor the chat list is on screen at retry 2, seen: .*unknown-screen" "$0"' "$(ls -d "$tmp"/out17b/scn-*/steps.tsv | head -1)"
t retry_sees_neither_password_once test "$(grep -o -F "$SECRET" "$tmp/stdin" | wc -l)" = 1
good_fixtures; f 02-login-a "вход в barechat имя пользователя"; f 02-login-a-retry2 "вход в barechat имя пользователя"; f 02-login-a-retry3 "чаты поиск комнат"; : >"$ev"; rm -f "$tmp/stdin" "$tmp/sway.pids" "$tmp/app.pids"
last17c="$(run_scn "$tmp/out17c")"
t retry_form_then_list_types_twice test "$(grep -o -F "$SECRET" "$tmp/stdin" | wc -l)" = 2
t retry_form_then_list_ok test "$(printf '%s' "$last17c" | grep -c 'step=login_a')" = 0
good_fixtures; rm -f "$tmp"/fix/02-login-a-retry* "$tmp/stdin"

sec; # ---- 18: sign-in done, the first sync still paints only «Чаты (N)» and a spinner: wait, bounded, then name the state ----
good_fixtures; rm -f "$tmp"/fix/02-login-a-retry* "$tmp"/fix/*.seen "$tmp"/fix/*.late; f 02-login-a "чаты сообщение"; f 02-login-a-retry2 "чаты (0)"; f 02-login-a-sync "чаты (0)"; f 02-login-a-sync.late "чаты поиск комнат"; : >"$ev"; rm -f "$tmp/stdin" "$tmp/sway.pids" "$tmp/app.pids"
last18="$(run_scn "$tmp/out18")"
t syncing_waits_then_list_not_failed test "$(printf '%s' "$last18" | grep -c 'step=login_a')" = 0
t syncing_waits_note bash -c 'grep -q "^login_a	OK.*first-sync spinner for [0-9]*s at retry 2, list shown, nothing retyped" "$0"' "$(ls -d "$tmp"/out18/scn-*/steps.tsv | head -1)"
t syncing_waits_password_once test "$(grep -o -F "$SECRET" "$tmp/stdin" | wc -l)" = 1
good_fixtures; rm -f "$tmp"/fix/02-login-a-retry* "$tmp"/fix/*.seen "$tmp"/fix/*.late; f 02-login-a "чаты сообщение"; f 02-login-a-retry2 "чаты (0)"; f 02-login-a-sync "чаты (0)"; : >"$ev"; rm -f "$tmp/stdin" "$tmp/sway.pids" "$tmp/app.pids"
last18b="$(run_scn "$tmp/out18b")"
t syncing_forever_fails_login_a test "${last18b%% table=*}" = "SCENARIO: FAIL step=login_a"
t syncing_forever_names_state bash -c 'grep -q "^login_a	FAIL.*still first-sync spinner after [0-9]*s" "$0"' "$(ls -d "$tmp"/out18b/scn-*/steps.tsv | head -1)"
t syncing_forever_password_once test "$(grep -o -F "$SECRET" "$tmp/stdin" | wc -l)" = 1
good_fixtures; rm -f "$tmp"/fix/02-login-a-retry* "$tmp"/fix/02-login-a-sync* "$tmp"/fix/*.seen "$tmp/stdin"

sec; # ---- 19: the edit step: green, red when the edit replaces the next message, red when the edited text is not shown ----
good_fixtures; rm -f "$tmp"/fix/*.seen "$tmp"/fix/*.late "$tmp/ids_same" "$tmp/next_replaces"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last19="$(run_scn "$tmp/out19")"; tbl19="$(ls -d "$tmp"/out19/scn-*/steps.tsv | head -1)"
t edit_green test "${last19%% table=*}" = "SCENARIO: OK steps=15"
t edit_rows_ok bash -c 'grep -q "^edit	OK" "$0" && grep -q "^next_after_edit	OK" "$0"' "$tbl19"
t edit_opened_by_key_not_click bash -c 'awk "/^wtype/ && /Up/ {u=NR} /cursor set/ {c=NR} END {exit !(u > 0)}" "$0"' "$ev"
t edit_peer_asked_for_ids test "$(grep -c '^peer ids ' "$ev")" = 2
# red 1: the next message is sent as another edit (the app stayed in edit mode)
: >"$ev"; touch "$tmp/next_replaces"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last19b="$(run_scn "$tmp/out19b")"
t edit_replaces_next_red test "${last19b%% table=*}" = "SCENARIO: FAIL step=next_after_edit"
t edit_replaces_next_reason bash -c 'grep -q "^next_after_edit	FAIL.*replaces an earlier message" "$0"' "$(ls -d "$tmp"/out19b/scn-*/steps.tsv | head -1)"
rm -f "$tmp/next_replaces"
# red 2: the edited text is not shown in A's chat
f 08d-edit-a "to-edit-@RUN@ сообщение"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last19c="$(run_scn "$tmp/out19c")"
t edit_text_missing_red test "${last19c%% table=*}" = "SCENARIO: FAIL step=edit"
t edit_text_missing_reason bash -c 'grep -q "^edit	FAIL.*edited text is not shown" "$0"' "$(ls -d "$tmp"/out19c/scn-*/steps.tsv | head -1)"
good_fixtures
# red 3: the edit box does not hold the old text (only the appended text is in it)
f 08c-edit-typed "сообщение v1"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last19d="$(run_scn "$tmp/out19d")"
t edit_box_lacks_old_text_red test "${last19d%% table=*}" = "SCENARIO: FAIL step=edit"
good_fixtures
# red 4: the edit sent no new event
: >"$ev"; touch "$tmp/ids_same"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last19e="$(run_scn "$tmp/out19e")"
t edit_no_new_event_red test "${last19e%% table=*}" = "SCENARIO: FAIL step=edit"
rm -f "$tmp/ids_same"

sec; # ---- WL_MEDIA polarity: unset = media steps entered, 0 = skipped (every run above), anything else stops early ----
good_fixtures
media_env=(); : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last20="$(run_scn "$tmp/out20")"
t media_unset_enters_media_steps test "${last20%% table=*}" = "SCENARIO: FAIL step=media_recv_file"
good_fixtures
media_env=(WL_MEDIA=yes); : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last20b="$(run_scn "$tmp/out20b")"
t media_yes_refused test "${last20b%% table=*}" = "SCENARIO: FAIL step=media_switch"
t media_yes_reason_names_switch bash -c 'grep -q "^media_switch	FAIL.*WL_MEDIA" "$0"' "$(ls -d "$tmp"/out20b/scn-*/steps.tsv | head -1)"
media_env=(WL_MEDIA=0)

sec; # ---- media steps as functions (the gates lane calls them too): extracted and run with stubs ----
# purpose: run media_recv_steps / media_send_steps from the scenario under test with every collaborator
#   stubbed. $1 function, $2 media_on. Prints the recorded `step` names, one per line, then wl_media calls as `CALL verb kind`.
run_media_fn() {
  local fn="$1" mon="$2" d; d="$(mktemp -d "$tmp/mf.XXXXXX")" || return 1
  sed -n "/^$fn() {/,/^}/p" "$dir/wl_scenario.sh" >"$d/fn.sh"
  [ -s "$d/fn.sh" ] || { echo "NOFUNC $fn"; return 1; }
  (
    here="$d"; out="$d/o"; log="$d/log"; run=R1; ua=ua; ub=ub; rid='!r:x'; media_on="$mon"; rec="$d/rec"; : >"$rec"
    mkdir -p "$out"
    printf '#!/bin/bash\nprintf "CALL %%s %%s\\n" "$1" "$2" >>"%s"\n[ "$2" = "${FAIL_KIND:-}" ] && { printf "FAIL no event"; exit 1; }\nprintf "OK file-$2"\n' "$rec" >"$d/wl_media.py"
    media_kinds() { command python3 "$dir/wl_media.py" kinds "$1"; }   # the real shared list, not the stub
    python3() { bash "$here/wl_media.py" "${@:2}"; }
    pw_of() { echo pw; }
    wait_text() { echo "WAIT $2 $3" >>"$rec"; return 0; }
    shot() { :; }
    sleep() { :; }
    fail() { echo "FAILCALLED $*" >>"$rec"; return 1; }
    step() { echo "STEP $1" >>"$rec"; }
    media_send_fail_evidence() { echo "EVIDENCE $1" >>"$rec"; }
    # shellcheck source=/dev/null
    . "$d/fn.sh"
    "$fn" >/dev/null 2>&1
    cat "$rec"
  )
}
exp_recv="STEP media_recv_file STEP media_recv_archive STEP media_recv_nonlatin STEP media_recv_image STEP media_recv_image_exif STEP media_recv_images_multi STEP media_recv_video STEP media_recv_voice STEP media_recv_video_note STEP media_recv_sticker"
recv_on="$(run_media_fn media_recv_steps 1 | grep '^STEP' | tr '\n' ' ' | sed 's/ $//' | sed 's/STEP/STEP/g')"
t media_recv_steps_on_one_step_per_kind_in_order test "$recv_on" = "$(printf '%s' "$exp_recv" | sed 's/ STEP/ STEP/g')"
t media_recv_steps_on_calls_wl_media_send_per_kind test "$(run_media_fn media_recv_steps 1 | grep -c '^CALL send ')" = 10
t media_recv_steps_off_no_step_no_call test -z "$(run_media_fn media_recv_steps 0)"
send_on="$(run_media_fn media_send_steps 1 | grep '^STEP' | tr '\n' ' ' | sed 's/ $//')"
exp_send="STEP media_send_file STEP media_send_archive STEP media_send_nonlatin STEP media_send_image STEP media_send_image_exif STEP media_send_images_multi STEP media_send_video STEP media_send_sticker STEP media_send_voice STEP media_send_video_note"
t media_send_steps_on_one_step_per_kind_in_order test "$send_on" = "$exp_send"
t media_send_steps_on_calls_app_send_per_kind test "$(run_media_fn media_send_steps 1 | grep '^CALL app-send ' | sed 's/^CALL app-send //' | tr '\n' ' ')" = "file archive nonlatin image image_exif images_multi video sticker voice video_note "
t media_send_steps_wait_for_the_names_of_file_archive_nonlatin bash -c 'o="$(cat)"; echo "$o" | grep -q "^WAIT media_send_file wl-doc-R1$" && echo "$o" | grep -q "^WAIT media_send_archive wl-arch-R1$" && echo "$o" | grep -q "^WAIT media_send_nonlatin отч" ' <<<"$(run_media_fn media_send_steps 1)"
t media_send_steps_off_no_step_no_call test -z "$(run_media_fn media_send_steps 0)"
# a missed send keeps A's frame and tree BEFORE the step fails, and only for the kind that missed
ms_fail="$(FAIL_KIND=images_multi run_media_fn media_send_steps 1)"
t media_send_miss_saves_evidence_then_fails bash -c 'test "$(printf "%s\n" "$0" | grep "^EVIDENCE images_multi$\|^FAILCALLED media_send_images_multi " | cut -d" " -f1 | tr "\n" " ")" = "EVIDENCE FAILCALLED "' "$ms_fail"
t media_send_miss_evidence_only_for_that_kind test "$(printf '%s\n' "$ms_fail" | grep -c '^EVIDENCE ')" = 1
t media_send_ok_no_evidence test "$(run_media_fn media_send_steps 1 | grep -c '^EVIDENCE ')" = 0
# the media actions run in bash children (wl_media.py -> WL_MEDIA_UI_CMD "bash -c media_ui"); a tree read that times out
# there calls stall_dump, so media_send_steps must export it (the 06.12 scn-20261206-063501 media_send_archive case logged
# "stall_dump: command not found" and left no dump). The wl_media.py stub is a child bash that calls stall_dump.
run_media_child_dump() {
  local d; d="$(mktemp -d "$tmp/mc.XXXXXX")" || return 1
  sed -n "/^media_send_steps() {/,/^}/p;/^export_fn_closure() {/,/^}/p" "$dir/wl_scenario.sh" >"$d/fn.sh"   # media_send_steps exports its helpers through export_fn_closure
  printf '#!/bin/bash\nstall_dump "child-$2" >/dev/null 2>&1 || echo "NODUMP $2" >>"%s/rec"\nprintf "OK file-$2"\n' "$d" >"$d/wl_media.py"
  (
    here="$d"; out="$d/o"; log="$d/log"; run=R1; ua=ua; ub=ub; rid='!r:x'; media_on=1; STAND_WL_RUN="$d/run"
    mkdir -p "$out" "$STAND_WL_RUN"; : >"$d/rec"; PATH="$tmp/bin:$PATH"
    say() { :; }
    # shellcheck source=/dev/null
    . "$dir/wl_stall.sh"
    media_kinds() { command python3 "$dir/wl_media.py" kinds "$1"; }
    python3() { bash "$here/wl_media.py" "${@:2}"; }
    pw_of() { echo pw; }; wait_text() { :; }; shot() { :; }; sleep() { :; }; fail() { :; }; step() { :; }
    # shellcheck source=/dev/null
    . "$d/fn.sh"
    media_send_steps >/dev/null 2>&1
    cat "$d/rec"; ls "$out" | grep '^stall-' || true
  )
}
printf '#!/bin/sh\necho "STUBGDB $*"\nexit 0\n' >"$tmp/bin/gdb"; chmod +x "$tmp/bin/gdb"
mc_out="$(run_media_child_dump)"
t media_child_has_stall_dump bash -c '! printf "%s\n" "$0" | grep -q "^NODUMP"' "$mc_out"
t media_child_dump_file_written bash -c 'printf "%s\n" "$0" | grep -qx "stall-child-file-1.txt"' "$mc_out"
t media_child_dumps_capped_at_three_across_children test "$(printf '%s\n' "$mc_out" | grep -c '^stall-')" = 3
rm -f "$tmp/bin/gdb"

sec; # ---- media_offline_steps (offline send, cancelled upload): extracted and run with stubs ----
# purpose: run media_offline_steps from the scenario under test. $1 media_on, $2 the wl_media.py verb that answers FAIL
#   (or none), $3 "nowait" = the text never shows as waiting to send. Prints the recorded calls in order.
run_off_fn() {
  local mon="$1" failverb="$2" nowait="$3" d; d="$(mktemp -d "$tmp/of.XXXXXX")" || return 1
  sed -n "/^media_offline_steps() {/,/^}/p" "$dir/wl_scenario.sh" >"$d/fn.sh"
  [ -s "$d/fn.sh" ] || { echo "NOFUNC"; return 1; }
  (
    here="$d"; out="$d/o"; log="$d/log"; run=R1; ua=ua; ub=ub; rid='!r:x'; media_on="$mon"; rec="$d/rec"; : >"$rec"
    mkdir -p "$out"
    printf '#!/bin/bash\nprintf "CALL %%s\\n" "$1" >>"%s"\n[ "$1" = "%s" ] && { echo "FAIL the %s went wrong"; exit 1; }\nprintf "OK done-$1"\n' "$rec" "$failverb" "$failverb" >"$d/wl_media.py"
    python3() { bash "$here/wl_media.py" "${@:2}"; }
    pw_of() { echo pw; }
    media_net_cut() { echo "CUT $1" >>"$rec"; }
    media_net_restore() { echo "RESTORE $1" >>"$rec"; }
    send_a() { echo "TEXT $1 $2" >>"$rec"; }
    sem_has() { [ "$nowait" != nowait ]; }
    waiting_needle() { echo w; }
    shot() { :; }
    sleep() { SECONDS=$((SECONDS + 10)); }
    fail() { echo "FAILCALLED $1" >>"$rec"; exit 1; }
    step() { echo "STEP $1" >>"$rec"; }
    # shellcheck source=/dev/null
    . "$d/fn.sh"
    exec 3>&1   # the function runs with stdout silenced, and `exit` in fail runs the trap under that redirect
    trap 'cat "$rec" >&3' EXIT
    media_offline_steps >/dev/null 2>&1
  )
}
off_ok="$(run_off_fn 1 none ok | tr '\n' ' ')"
t offline_steps_pass_order test "$off_ok" = "CUT media_offline_send TEXT wl-queued-text-R1 media_offline_send CALL offline-stage RESTORE media_offline_send CALL offline-verify STEP media_offline_send CUT media_cancel_upload CALL cancel-stage RESTORE media_cancel_upload CALL cancel-verify STEP media_cancel_upload "
t offline_steps_off_nothing test -z "$(run_off_fn 0 none ok)"
t offline_steps_control_not_found_fails_offline_send bash -c '[ "$(cat)" = "FAILCALLED media_offline_send" ] || exit 1' <<<"$(run_off_fn 1 offline-stage ok | grep FAILCALLED)"
t offline_steps_message_never_leaves_fails_offline_send bash -c 'o="$(cat)"; echo "$o" | grep -q "^FAILCALLED media_offline_send$" && ! echo "$o" | grep -q "^STEP"' <<<"$(run_off_fn 1 offline-verify ok)"
t offline_steps_text_never_queued_fails_before_file bash -c 'o="$(cat)"; echo "$o" | grep -q "^FAILCALLED media_offline_send$" && ! echo "$o" | grep -q "CALL offline-stage"' <<<"$(run_off_fn 1 none nowait)"
t offline_steps_cancel_control_not_found_fails_cancel bash -c 'o="$(cat)"; echo "$o" | grep -q "^FAILCALLED media_cancel_upload$" && echo "$o" | grep -q "^STEP media_offline_send$" && ! echo "$o" | grep -q "^STEP media_cancel_upload"' <<<"$(run_off_fn 1 cancel-stage ok)"
t offline_steps_cancelled_file_arrives_fails_cancel bash -c 'o="$(cat)"; echo "$o" | grep -q "^FAILCALLED media_cancel_upload$" && ! echo "$o" | grep -q "^STEP media_cancel_upload"' <<<"$(run_off_fn 1 cancel-verify ok)"
t offline_steps_cancel_restores_the_server_before_verify bash -c 'o="$(cat)"; r=$(echo "$o" | grep -n "^RESTORE media_cancel_upload" | cut -d: -f1); v=$(echo "$o" | grep -n "^CALL cancel-verify" | cut -d: -f1); [ -n "$r" ] && [ "$r" -lt "$v" ]' <<<"$(run_off_fn 1 none ok)"

sec; # ---- media_send_large_steps (step media_send_file_large, one large file from the app): extracted and run with stubs ----
# purpose: run media_send_large_steps from the scenario under test. $1 media_on, $2 what `peer uploadlimit` prints
#   (empty and rc 1 for "fail"), $3 "failmedia" = wl_media.py large-send answers FAIL, "nobubble" = the file name never
#   shows. Prints the recorded calls in order; the large-send call records its env WL_UPLOAD_LIMIT / WL_LARGE_WAIT_S.
run_large_fn() {
  local mon="$1" plim="$2" mode="$3" wml="${4-1}" d; d="$(mktemp -d "$tmp/lg.XXXXXX")" || return 1
  sed -n "/^media_send_large_steps() {/,/^}/p" "$dir/wl_scenario.sh" >"$d/fn.sh"
  [ -s "$d/fn.sh" ] || { echo "NOFUNC"; return 1; }
  (
    here="$d"; out="$d/o"; log="$d/log"; run=R1; ua=ua; ub=ub; rid='!r:x'; media_on="$mon"; rec="$d/rec"; tokB=/t/b; LARGE_WAIT_S=300; : >"$rec"
    mkdir -p "$out"
    if [ "$wml" = unset ]; then unset WL_MEDIA_LARGE; else WL_MEDIA_LARGE="$wml"; fi
    printf '#!/bin/bash\nprintf "CALL %%s limit=[%%s] wait=[%%s]\\n" "$1" "$WL_UPLOAD_LIMIT" "$WL_LARGE_WAIT_S" >>"%s"\n[ "%s" = failmedia ] && { echo "FAIL the large file went wrong"; exit 1; }\nprintf "OK wl-large-R1.bin 1 bytes"\n' "$rec" "$mode" >"$d/wl_media.py"
    python3() { bash "$here/wl_media.py" "${@:2}"; }
    peer() { echo "PEER $*" >>"$rec"; if [ "$plim" = fail ]; then echo "unknown http=401"; return 1; fi; echo "$plim"; }
    pw_of() { echo pw; }
    wait_text() { echo "WAIT $2 $3 $4" >>"$rec"; [ "$mode" != nobubble ]; }
    shot() { :; }
    sleep() { :; }
    say() { :; }
    fail() { echo "FAILCALLED $1" >>"$rec"; exit 1; }
    step() { echo "STEP $1" >>"$rec"; }
    # shellcheck source=/dev/null
    . "$d/fn.sh"
    exec 3>&1
    trap 'cat "$rec" >&3' EXIT
    media_send_large_steps >/dev/null 2>&1
  )
}
lg_ok="$(run_large_fn 1 2048 ok | tr '\n' ' ')"
t large_pass_order test "$lg_ok" = "PEER uploadlimit /t/b CALL large-send limit=[2048] wait=[300] WAIT media_send_file_large wl-large-R1 300 STEP media_send_file_large "
t large_off_nothing test -z "$(run_large_fn 0 2048 ok)"
t large_default_on_unset_runs_step test "$(run_large_fn 1 2048 ok unset | tr '\n' ' ')" = "$lg_ok"
t large_zero_no_step_no_peer_call test -z "$(run_large_fn 1 2048 ok 0)"
t large_unset_but_media_off_nothing test -z "$(run_large_fn 0 2048 ok unset)"
t large_one_on_but_media_off_nothing test -z "$(run_large_fn 0 2048 ok 1)"
t large_limit_none_passes_no_limit test "$(run_large_fn 1 none ok | grep -c 'limit=\[\]')" = 1
t large_limit_lookup_fails_passes_no_limit_and_still_runs bash -c 'o="$(cat)"; echo "$o" | grep -q "limit=\[\]" && echo "$o" | grep -q "^STEP media_send_file_large$"' <<<"$(run_large_fn 1 fail ok)"
t large_media_fail_fails_step bash -c 'o="$(cat)"; echo "$o" | grep -q "^FAILCALLED media_send_file_large$" && ! echo "$o" | grep -q "^STEP\|^WAIT"' <<<"$(run_large_fn 1 2048 failmedia)"
t large_bubble_never_appears_fails_step bash -c 'o="$(cat)"; echo "$o" | grep -q "^WAIT media_send_file_large wl-large-R1 300$" && echo "$o" | grep -q "^FAILCALLED media_send_file_large$" && ! echo "$o" | grep -q "^STEP"' <<<"$(run_large_fn 1 2048 nobubble)"
t large_wait_constant_is_300_and_not_a_raised_existing_timeout bash -c 'grep -q "^LARGE_WAIT_S=\"\${WL_LARGE_WAIT_S:-300}\"" "$0"' "$dir/wl_scenario.sh"
t large_runs_after_send_steps_before_offline bash -c 'a=$(grep -n "^media_send_steps$" "$0" | cut -d: -f1); b=$(grep -n "^media_send_large_steps$" "$0" | cut -d: -f1); c=$(grep -n "^media_offline_steps$" "$0" | cut -d: -f1); [ "$a" -lt "$b" ] && [ "$b" -lt "$c" ]' "$dir/wl_scenario.sh"
# wl_peer.py uploadlimit against a stub server: the number, the word none, and an error that is not hidden
cat >"$tmp/hs_lim.py" <<'S'
import http.server, json, sys
mode = sys.argv[2]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        ok = self.path == "/_matrix/media/v3/config" and self.headers.get("Authorization") == "Bearer tok"
        body = {"m.upload.size": 52428800} if mode == "num" else {}
        b = json.dumps(body if ok else {"errcode": "M_UNKNOWN_TOKEN"}).encode()
        self.send_response(200 if ok else 401); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
S
echo tok >"$tmp/toklim"; echo bad >"$tmp/toklim_bad"
for m in num absent; do
  pl=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  python3 "$tmp/hs_lim.py" "$pl" $m & srvl=$!; sleep 1
  eval "rl_$m=\"\$(WL_HS_URL=http://127.0.0.1:$pl python3 "$dir/wl_peer.py" uploadlimit "$tmp/toklim" 2>&1)\"; rcl_$m=\$?"
  if [ $m = num ]; then rl_bad="$(WL_HS_URL=http://127.0.0.1:$pl python3 "$dir/wl_peer.py" uploadlimit "$tmp/toklim_bad" 2>&1)"; rcl_bad=$?; fi
  kill $srvl; wait $srvl 2>/dev/null
done
t uploadlimit_prints_the_number test "$rl_num" = 52428800
t uploadlimit_absent_prints_none_rc0 test "$rl_absent|$rcl_absent" = "none|0"
t uploadlimit_http_error_is_rc1_and_named test "$rl_bad|$rcl_bad" = "unknown http=401|1"

sec; # ---- 20: wait_text reads the accessibility tree; a miss or an unavailable reader fails the step ----
good_fixtures; rm -f "$tmp"/fix/*.seen "$tmp"/fix/*.late "$tmp/ids_same" "$tmp/next_replaces"; : >"$tmp/sem.calls"
# the start frame shows nothing the needle knows; the tree has the text
f 01-start-a "unreadable-frame-no-needle"; echo hit >"$tmp/sem_mode"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last20="$(run_scn "$tmp/out20")"; log20="$(ls -dt "$tmp"/out20/scn-*/scenario.log | head -1)"; tbl20="$(ls -dt "$tmp"/out20/scn-*/steps.tsv | head -1)"
t sem_hit_start_a_passes_without_ocr_match bash -c 'grep -q "^start_a	OK" "$0"' "$tbl20"
t sem_hit_logged_as_semantics bash -c 'grep -Eq "^wait_text start_a: semantics( matched: .+)?$" "$0"' "$log20"
t sem_hit_reader_was_asked_with_pid_and_regex bash -c 'grep -q "^sem has --regex --pid [0-9]* (barechat login|вход в barechat|username|имя пользователя)$" "$0"' "$tmp/sem.calls"
# the reader finds nothing: the step fails, and neither the OCR nor a pointer click is called
echo miss >"$tmp/sem_mode"; good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids" "$tmp/ocr.calls"
last20b="$(run_scn "$tmp/out20b")"
t sem_miss_fails_start_a test "${last20b%% table=*}" = "SCENARIO: FAIL step=start_a"
atspi20b="$(ls -dt "$tmp"/out20b/scn-*/01-start-a-atspi.txt | head -1)"
t sem_miss_saves_full_tree_text_next_to_shot test -s "$atspi20b"
t sem_miss_tree_text_has_every_node_with_states_and_bounds bash -c 'grep -q "^0.frame.showing,visible.0,0,1280,800.BareChat" "$0" && grep -q "^1.label.visible.-1,-1,-1,-1.1 комната" "$0"' "$atspi20b"
t sem_miss_tree_text_masks_logins bash -c '! grep -q "be_alice_x1y2z3" "$0" && grep -q "<login>" "$0"' "$atspi20b"
t sem_hit_saves_no_tree_text test -z "$(ls "$(dirname "$log20")"/*-atspi.txt 2>/dev/null)"
t sem_miss_no_ocr_fallback_logged bash -c '! grep -q "^wait_text start_a: ocr$" "$0"' "$(ls -dt "$tmp"/out20b/scn-*/scenario.log | head -1)"
t sem_miss_no_pointer_click bash -c '! grep -q "^swaymsg .*cursor" "$0"' "$ev"
# the reader is unavailable (no bus): the step fails with that reason, a good frame does not save it
echo absent >"$tmp/sem_mode"; good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last20c="$(run_scn "$tmp/out20c")"; log20c="$(ls -dt "$tmp"/out20c/scn-*/scenario.log | head -1)"
t sem_unavailable_fails_start_a test "${last20c%% table=*}" = "SCENARIO: FAIL step=start_a"
t sem_unavailable_reason_in_steps bash -c 'grep -q "accessibility tree unavailable (rc 2)" "$0"' "$(ls -dt "$tmp"/out20c/scn-*/steps.tsv | head -1)"
t sem_unavailable_no_ocr_fallback bash -c '! grep -q "^wait_text start_a: ocr$" "$0"' "$log20c"
good_fixtures; rm -f "$tmp/sem_mode"

sec; # ---- wait_text on a miss writes the FULL last-poll text (masked) to <frame>-names.txt, before the tree is re-read ----
# purpose: run wait_text from the scenario under test with shot/sem_has/sem_text/sem_tree_save stubbed.
# input: $1 mode (hit|miss), $2 names text, $3 optional tree text the saved tree gets (for the defunct line). Prints the out dir.
wt_run() {
  local d; d="$(mktemp -d "$tmp/wt.XXXXXX")" || return 1
  { sed -n '/^mask_logins() {/,/^}/p' "$dir/wl_scenario.sh"; sed -n '/^wait_text() {/,/^}/p' "$dir/wl_scenario.sh"; } >"$d/fn.sh"
  [ -s "$d/fn.sh" ] || return 1
  (
    out="$d/o"; mkdir -p "$out"; sync_wait=1; wait_pct=0; sem_why=x
    WT_MODE="$1"; WT_NAMES="$2"; WT_TREE="${3:-}"
    shot() { :; }; sleep() { :; }; fail() { echo "FAILCALLED $*" >>"$d/log"; return 1; }
    say() { printf '%s\n' "$*" >>"$d/log"; }
    sem_has() { [ "$WT_MODE" = hit ]; }
    sem_text() { printf '%s\n' "$WT_NAMES"; }
    sem_tree_save() { printf '%s\n' "$WT_TREE" >"$1"; }
    # shellcheck source=/dev/null
    . "$d/fn.sh"
    wait_text frm step_x needle_y >/dev/null 2>&1
  )
  echo "$d"
}
wt_names40="$(for i in $(seq 1 40); do printf 'node_name_number_%02d\n' "$i"; done)"
wt_d1="$(wt_run miss "$wt_names40")"
t wait_text_miss_names_file_has_all_40_names test "$(grep -c '^node_name_number_' "$wt_d1/o/frm-names.txt")" = 40
t wait_text_miss_log_line_names_the_file bash -c 'grep -q "full names in .*/frm-names.txt" "$0"' "$wt_d1/log"
t wait_text_miss_log_preview_stays_short bash -c '! grep -q "node_name_number_40" "$0"' "$wt_d1/log"
wt_d2="$(wt_run miss "$(printf 'plain\nbc_lin_abc123\n@bob:srv.example\n')")"
t wait_text_miss_names_file_masks_logins bash -c '! grep -q "bc_lin_abc123" "$0" && ! grep -q "@bob:" "$0" && grep -q "plain" "$0" && grep -q "<login>" "$0"' "$wt_d2/o/frm-names.txt"
wt_d3="$(wt_run miss "$wt_names40" "$(printf '0\tframe\tdefunct\t0,0,0,0\tBareChat\t')")"
t wait_text_defunct_reread_adds_say_line bash -c 'grep -q "^wait_text step_x: re-read tree has defunct nodes; last poll names are in .*/frm-names.txt$" "$0"' "$wt_d3/log"
t wait_text_healthy_reread_no_defunct_line bash -c '! grep -q "defunct" "$0"' "$wt_d1/log"
t wait_text_healthy_state_named_like_defunct_in_name_no_line bash -c '! grep -q "defunct nodes" "$0"' "$(wt_run miss "$wt_names40" "$(printf '0\tframe\tshowing\t0,0,0,0\tdefunct\t')")/log"
wt_d4="$(wt_run hit "$wt_names40")"
t wait_text_hit_writes_no_names_file test -z "$(ls "$wt_d4/o"/*-names.txt 2>/dev/null)"

# chat opened is read from the tree: the frame stays without the chat text, the join step fails (the tree is the
# only source; the stub mirrors the fixture frame), and nothing is clicked by position
good_fixtures; f 05-chat-a "чаты поиск комнат"; f 04-list-a "чаты поиск комнат @ROOM@ принять"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids" "$tmp/sem_mode"
last20d="$(run_scn "$tmp/out20d")"
t chat_opened_tree_miss_fails_a_step bash -c 'case "$0" in "SCENARIO: FAIL step="*) exit 0;; *) exit 1;; esac' "${last20d%% table=*}"
t chat_opened_tree_miss_no_pointer_click bash -c '! grep -q "^swaymsg .*cursor press" "$0"' "$ev"
good_fixtures

sec; # ---- 21: clicks go through the app's accessibility tree first (sem_act), frame coordinates only as the fallback ----
# the whole scenario with act = ok: nothing is clicked by position (no pointer press at all), the log names the path
good_fixtures; rm -f "$tmp"/fix/*.seen "$tmp"/fix/*.late "$tmp/ids_same" "$tmp/next_replaces"; : >"$tmp/sem.calls"
rm -f "$tmp/act_mode"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last21="$(run_scn "$tmp/out21")"; log21="$(ls -dt "$tmp"/out21/scn-*/scenario.log | head -1)"
t act_ok_run_passes test "${last21%% table=*}" = "SCENARIO: OK steps=15"
t act_ok_click_at_not_called bash -c '! grep -q "^swaymsg .*cursor press" "$0"' "$ev"
t act_ok_composer_logged_semantics bash -c 'grep -q "^composer: semantics$" "$0" && ! grep -q "^composer: frame$" "$0"' "$log21"
t act_ok_search_accept_row_logged_semantics bash -c 'grep -q "^search field: semantics$" "$0" && grep -q "^accept: semantics$" "$0" && grep -q "^room row: semantics$" "$0"' "$log21"
t act_ok_composer_asked_with_pid_role_and_label bash -c 'grep -q "^sem act --regex --pid [0-9]* --role text ^(message|сообщение|add a caption|добавьте подпись)$" "$0"' "$tmp/sem.calls"
t act_ok_accept_asked_without_role bash -c 'grep -q "^sem act --regex --pid [0-9]* ^(accept|принять)\\\\b$" "$0"' "$tmp/sem.calls"
t act_ok_search_asked_by_name_not_id bash -c 'grep -Eiq "^sem act --regex --pid [0-9]* \(search rooms\|поиск комнат\)$" "$0" && ! grep -q "^sem act --id " "$0"' "$tmp/sem.calls"
# act answers rc 1 (no such node / no action): the FIRST act step (the room search field) fails the run with the
# reason line, and nothing is clicked by position (no pointer move at all)
echo fail >"$tmp/act_mode"; good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last21b="$(run_scn "$tmp/out21b")"; log21b="$(ls -dt "$tmp"/out21b/scn-*/scenario.log | head -1)"
t act_fail_run_fails_at_invite_a test "${last21b%% table=*}" = "SCENARIO: FAIL step=invite_a"
t act_fail_no_pointer_move_at_all bash -c '! grep -q "^swaymsg .*cursor" "$0"' "$ev"
t act_fail_reason_line_logged bash -c 'grep -q "^search field: semantics missed (rc 1): MISS stub: no node matches; tree dump: .*/miss-search-field.txt$" "$0"' "$log21b"
t act_fail_tree_dump_saved test -f "$(dirname "$log21b")/miss-search-field.txt"
t act_fail_no_frame_path_logged bash -c '! grep -q ": frame$" "$0"' "$log21b"
t act_fail_step_note_has_reason bash -c 'grep -q "room search field: search field: semantics missed (rc 1)" "$0"' "$(ls -dt "$tmp"/out21b/scn-*/steps.tsv | head -1)"
# act UNAVAILABLE (no bus): the same failure, rc 2 and the reason in the line
echo unavailable >"$tmp/act_mode"; good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last21c="$(run_scn "$tmp/out21c")"; log21c="$(ls -dt "$tmp"/out21c/scn-*/scenario.log | head -1)"
t act_unavailable_run_fails_at_invite_a test "${last21c%% table=*}" = "SCENARIO: FAIL step=invite_a"
t act_unavailable_reason_line bash -c 'grep -q "^search field: semantics missed (rc 2): UNAVAILABLE no accessibility bus: stub$" "$0"' "$log21c"
rm -f "$tmp/act_mode"

# stall_dump from the first line of the scenario: the login-phase tree read times out (rc 124, the 06.12 scn-20261206-042550
# login_a case), wl_gates.sh is not sourced yet (WL_GATES unset); the dump file and its log line must exist
printf '#!/bin/sh\necho "STUBGDB $*"\nexit 0\n' >"$tmp/bin/gdb"; chmod +x "$tmp/bin/gdb"
echo "поиск комнат" >"$tmp/sem_hang"; good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last22="$(unset WL_GATES; export WL_SEMANTICS_TIMEOUT=1; run_scn "$tmp/out22")"; log22="$(ls -dt "$tmp"/out22/scn-*/scenario.log | head -1)"
t stall_login_run_fails_at_login_a test "${last22%% table=*}" = "SCENARIO: FAIL step=login_a"
t stall_login_reason_is_rc124 bash -c 'grep -q "accessibility tree unavailable (rc 124)" "$0"' "$(ls -dt "$tmp"/out22/scn-*/steps.tsv | head -1)"
t stall_login_dump_file_written bash -c 'f=$(ls "$(dirname "$0")"/stall-*-1.txt 2>/dev/null | head -1); test -n "$f" && grep -q "^== threads" "$f" && grep -q "STUBGDB" "$f"' "$log22"
t stall_login_log_line bash -c 'grep -Eq "^stall_dump step=sem-[a-z_]+ file=stall-sem-[a-z_]+-1.txt stack=gdb$" "$0"' "$log22"
t stall_login_dumps_capped_at_three bash -c 'test "$(ls "$(dirname "$0")"/stall-*.txt | wc -l)" -le 3' "$log22"
rm -f "$tmp/sem_hang" "$tmp/bin/gdb"; good_fixtures

# the app dies mid-run: the failing step's fail() leaves crash-<pid>.txt with coredumpctl info of that pid and a log line
printf '#!/bin/sh\necho "STUBCORE $*"\necho "Signal: 11 (SEGV)"\n' >"$tmp/bin/coredumpctl"; chmod +x "$tmp/bin/coredumpctl"
touch "$tmp/app_dies"; echo "поиск комнат" >"$tmp/sem_hang"; good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last23="$(unset WL_GATES; export WL_SEMANTICS_TIMEOUT=1 WL_STALL_DUMP=0; run_scn "$tmp/out23")"; log23="$(ls -dt "$tmp"/out23/scn-*/scenario.log | head -1)"
t crash_run_fails test "${last23#SCENARIO: FAIL}" != "$last23"
t crash_file_written bash -c 'f=$(ls "$(dirname "$0")"/crash-*.txt 2>/dev/null | head -1); test -n "$f" && grep -q "^STUBCORE info [0-9]* --no-pager$" "$f" && grep -q "Signal: 11" "$f"' "$log23"
t crash_log_line bash -c 'grep -Eq "^crash_dump pid=[0-9]+ file=crash-[0-9]+.txt$" "$0"' "$log23"
rm -f "$tmp/app_dies" "$tmp/sem_hang" "$tmp/bin/coredumpctl"; good_fixtures

# composer_read: the tree's text (lower case, one line) into composer_txt; a miss or an unavailable tree fails the step with
# the reason; no colour mask, no OCR (the stubs record a call and the test goes red)
cr_read() { # cr_read <sem_field output; - = no composer node (rc 1); down = no tree (rc 2)>: prints composer_txt or "FAIL <step>: <reason>",
  # through the scenario's own composer_read (the copy under test) over a stub WL_SEMANTICS_CMD
  local d; d="$(mktemp -d "$tmp/cr.XXXXXX")" || return 1
  { sed -n '/^composer_needle() /p;/^composer_read() {/,/^}/p' "$scn"; } >"$d/fn.sh"
  printf '#!/bin/bash\n[ "$SEMF" = - ] && exit 1\n[ "$SEMF" = down ] && { echo "cannot reach the AT-SPI bus (stub)"; exit 2; }\nprintf "%%b" "$SEMF"\n' >"$d/semstub"; chmod +x "$d/semstub"
  (
    export SEMF="$1" STAND_WL_RUN="$d" WL_SEMANTICS_CMD="$d/semstub"
    for g in ocr composer_text word_at frame_size bubble_text magick tesseract identify; do eval "$g() { echo $g >>\"$tmp/frames_called\"; return 97; }"; done
    fail() { echo "FAIL $1: $2"; exit 0; }
    # shellcheck source=/dev/null
    . "$d/fn.sh"
    composer_read frame.png && printf '%s' "$composer_txt"
  )
}
t composer_read_takes_semantics_text_lowercased test "$(cr_read 'Hello-From-A-1')" = "hello-from-a-1"
t composer_read_semantics_multiline_is_one_line test "$(cr_read 'Line One\nLine  Two')" = "line one line two"

t composer_read_tree_miss_fails_with_needle test "$(cr_read -)" = "FAIL frame.png: accessibility tree has no composer text field matching ^(message|сообщение|add a caption|добавьте подпись)"
t composer_read_tree_down_fails_with_phrase test "$(cr_read down)" = "FAIL frame.png: accessibility tree unavailable (rc 2): cannot reach the AT-SPI bus (stub)"
t composer_read_no_frame_helper_called test ! -s "$tmp/frames_called"
# the whole run, every group above: no frame reader was called by any scenario run
t no_frame_helper_called_in_any_run test ! -s "$tmp/frames_called"

sec; # ---- media_ui submit / send: verified by the tree (the staged file decides; the chooser's registry node may linger
#   after its dialog is closed and does not fail a staged send; staged attachment gone after send) ----
# purpose: run the scenario's own media_ui (copy under test) over a stub reader. MUI_UP: the chooser is in the registry
#   (0 yes, 1 no); MUI_STG: the staged-file / Remove attachment node (0 present, 1 absent, 2 tree unavailable);
#   MUI_LOC: text of the chooser's location entry ('-' = unreadable); MUI_SEQ: file of successive reads (one line per
#   read, the last line repeats; wins over MUI_LOC); MUI_SET: settext verb (ok = prints SET, fail = rc 1 with a
#   reason; every call is recorded with its --text in $d/settexts). Prints the verb's stdout, then "rc=N".
mui_run() { # mui_run <verb> [args...]
  local d; d="$(mktemp -d "$tmp/mui.XXXXXX")" || return 1
  { for fn in say mask_logins sem_tree_save sem_has media_sem_act composer_focus composer_needle chooser_app_re chooser_cancel_needle chooser_open_needle chooser_confirm media_staged_needle media_location_set media_location_check media_stage_wait media_sent_check media_ui; do
      sed -n "/^$fn() {/,/^}/p; /^$fn() { printf/p" "$scn"; done; } >"$d/fn.sh"
  cat >"$d/sem" <<'STUB'
#!/bin/bash
echo "$*" >>"$MUI_DIR/calls"
case "$1" in
  # the chooser's first Text node is its window ("flutter picker"); only --role text reaches the location entry
  field) case " $* " in *" --role text "*) ;; *) echo "flutter picker"; exit 0 ;; esac
         if [ -n "${MUI_SEQ:-}" ]; then
           n=$(( $(cat "$MUI_DIR/seqn" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$MUI_DIR/seqn"
           l="$(sed -n "${n}p" "$MUI_SEQ")"; [ -n "$l" ] || l="$(tail -n1 "$MUI_SEQ")"
           [ "$l" = - ] && exit 1; printf '%s\n' "$l"; exit 0
         fi
         [ "$MUI_LOC" = - ] && exit 1; printf '%s\n' "$MUI_LOC"; exit 0 ;;
  settext) txt=""; while [ $# -gt 0 ]; do [ "$1" = --text ] && txt="$2"; shift; done
         printf '%s\n' "$txt" >>"$MUI_DIR/settexts"
         if [ "${MUI_SET:-ok}" = fail ]; then echo "no node with an EditableText interface (stub)" >&2; exit 1; fi
         echo "SET $txt"; exit 0 ;;
  tree) echo "0 application stub"; exit 0 ;;
  act) [ "${MUI_ACT:-0}" = 0 ] && { echo ACTED; exit 0; }; echo "MISS no Open (stub)" >&2; exit 1 ;;
  has) case "$*" in
         *--app-name*) exit "$MUI_UP" ;;
         *) [ "$MUI_STG" = 2 ] && { echo "cannot reach the bus (stub)"; exit 2; }; exit "$MUI_STG" ;;
       esac ;;
esac
STUB
  chmod +x "$d/sem"; mkdir -p "$d/o" "$d/run"; echo 4242 >"$d/run/app.pid"
  (
    export MUI_DIR="$d" WL_SEMANTICS_CMD="$d/sem" STAND_WL_RUN="$d/run" here="$dir"
    out="$d/o"; log="$d/log"
    sleep() { :; }
    wl_input() { echo "input $*" >>"$d/inputs"; [ "$1" = type ] && cat >>"$d/typed"; return 0; }
    for g in ocr wl_frame click_at; do eval "$g() { echo $g >>\"$tmp/frames_called\"; return 97; }"; done
    sem_select_all() { echo "SELECTED ${MUI_SEL:-2}"; }; chooser_files_needle() { echo files; }
    # shellcheck source=/dev/null
    . "$d/fn.sh"
    media_ui "$@"; echo "rc=$?"
  ) >"$d/stdout" 2>&1
  echo "$d"
}
mui_env() { MUI_UP=1 MUI_STG=0 MUI_LOC=/x/wl-doc-1.pdf MUI_SET=ok MUI_SEQ=; export MUI_UP MUI_STG MUI_LOC MUI_SET MUI_SEQ; }
mui_env
d="$(mui_run submit /x/wl-doc-1.pdf wl-doc-1.pdf)"
t submit_staged_and_chooser_gone_passes grep -q '^rc=0$' "$d/stdout"
t submit_sets_path_by_settext_and_types_nothing bash -c 'test "$(tr "\n" "|" <"$0/inputs")" = "input key ctrl+l|" && test "$(cat "$0/settexts")" = /x/wl-doc-1.pdf && ! test -e "$0/typed"' "$d"
t submit_settext_uses_the_location_entry_selection bash -c 'grep -q "^settext --regex --role text --pid 4242 --app-name .* ^ --text /x/wl-doc-1.pdf$" "$0/calls"' "$d"
t submit_confirms_with_the_open_push_button_of_the_chooser bash -c 'grep -q "^act --regex --pid 4242 --app-name .*--role push button .*(открыть|open|выбрать|select)" "$0/calls"' "$d"
export MUI_ACT=1; d="$(mui_run submit /x/wl-doc-1.pdf wl-doc-1.pdf)"; mui_env; unset MUI_ACT
t submit_no_open_button_falls_back_to_return_once bash -c 'test "$(tr "\n" "|" <"$0/inputs")" = "input key ctrl+l|input key Return|" && grep -q "no Open button action" "$0/log" && grep -q "^rc=0$" "$0/stdout"' "$d"
MUI_UP=0; d="$(mui_run submit /x/wl-doc-1.pdf wl-doc-1.pdf)"; mui_env
t submit_staged_accepts_lingering_chooser_node bash -c 'grep -q "^rc=0$" "$0" && ! grep -q "still open" "$0" && test ! -s "$0/o/17-submit-atspi.txt"' "$d/stdout"
MUI_STG=1; d="$(mui_run submit /x/wl-doc-1.pdf wl-doc-1.pdf)"; mui_env
t submit_not_staged_fails_and_names_the_file bash -c 'grep -q "the staged file wl-doc-1.pdf is not shown above the composer" "$0" && ! grep -q "still open" "$0" && grep -q "^rc=1$" "$0"' "$d/stdout"
t submit_not_staged_saves_tree bash -c 'test -s "$0/o/17-submit-atspi.txt"' "$d"
MUI_UP=0; MUI_STG=1; d="$(mui_run submit /x/wl-doc-1.pdf wl-doc-1.pdf)"; mui_env
t submit_both_missing_names_both bash -c 'grep -q "still open" "$0" && grep -q "not shown above the composer" "$0"' "$d/stdout"
MUI_STG=2; d="$(mui_run submit /x/wl-doc-1.pdf wl-doc-1.pdf)"; mui_env
t submit_tree_unreadable_is_a_failure_with_reason bash -c 'grep -q "could not be read to find the staged file (accessibility tree unavailable (rc 2)" "$0" && grep -q "^rc=1$" "$0"' "$d/stdout"
# the location entry: set by settext; settext failing -> typed (reason said); a wrong read -> set again, at most 3 times
MUI_SET=fail; d="$(mui_run submit /x/wl-doc-1.pdf wl-doc-1.pdf)"; mui_env
t submit_settext_failure_falls_back_to_typing_and_says_why bash -c 'test "$(tr "\n" "|" <"$0/inputs")" = "input key ctrl+l|input type|" && test "$(cat "$0/typed")" = /x/wl-doc-1.pdf && grep -q "^submit: settext failed (rc 1: no node with an EditableText interface (stub)); typing the path$" "$0/log" && grep -q "^rc=0$" "$0/stdout"' "$d"
printf '%s\n' x/wl-doc-1.pdf /x/wl-doc-1.pdf >"$tmp/seq_a"
MUI_SEQ="$tmp/seq_a"; d="$(mui_run submit /x/wl-doc-1.pdf wl-doc-1.pdf)"; mui_env
t location_wrong_once_sets_again_then_stops_when_right bash -c 'test "$(wc -l <"$0/settexts")" = 2 && test "$(grep -c "^field" "$0/calls")" = 2 && test "$(tr "\n" "|" <"$0/inputs")" = "input key ctrl+l|input key ctrl+l|input key ctrl+a|" && grep -q "holds \[x/wl-doc-1.pdf\] not the path" "$0/log" && grep -q "holds the path" "$0/log" && grep -q "^rc=0$" "$0/stdout"' "$d"
printf '%s\n' bad bad bad bad >"$tmp/seq_b"
MUI_SEQ="$tmp/seq_b"; d="$(mui_run submit /x/wl-doc-1.pdf wl-doc-1.pdf)"; mui_env
t location_never_right_gives_up_after_3_sets_and_goes_on bash -c 'test "$(wc -l <"$0/settexts")" = 4 && test "$(grep -c "^field" "$0/calls")" = 4 && grep -q "after 3 attempts to set it; going on" "$0/log" && grep -q "^act " "$0/calls" && grep -q "^rc=0$" "$0/stdout"' "$d"
printf '%s\n' bad bad /x/wl-doc-1.pdf >"$tmp/seq_c"
MUI_SEQ="$tmp/seq_c"; d="$(mui_run submit /x/wl-doc-1.pdf wl-doc-1.pdf)"; mui_env
t location_right_on_third_read_took_two_resets bash -c 'test "$(wc -l <"$0/settexts")" = 3 && test "$(grep -c "^field" "$0/calls")" = 3' "$d"
MUI_SET=fail; MUI_SEQ="$tmp/seq_a"; d="$(mui_run submit /x/wl-doc-1.pdf wl-doc-1.pdf)"; mui_env
t location_reset_falls_back_to_typing_when_settext_fails bash -c 'test "$(grep -c "^input type" "$0/inputs")" = 2 && grep -q "holds the path" "$0/log"' "$d"
MUI_LOC=x/wl-doc-1.pdf; d="$(mui_run submit /x/wl-doc-1.pdf wl-doc-1.pdf)"; mui_env
t location_wrong_forever_with_fixed_loc_stops_at_3 bash -c 'test "$(wc -l <"$0/settexts")" = 4 && grep -q "^rc=0$" "$0/stdout"' "$d"
MUI_LOC="  /x/wl-doc-1.pdf "; d="$(mui_run submit /x/wl-doc-1.pdf wl-doc-1.pdf)"; mui_env
t submit_location_exact_path_with_blanks_not_reset bash -c 'test "$(wc -l <"$0/settexts")" = 1' "$d"
MUI_LOC=-; d="$(mui_run submit /x/wl-doc-1.pdf wl-doc-1.pdf)"; mui_env
t submit_unreadable_location_does_not_reset bash -c 'test "$(wc -l <"$0/settexts")" = 1 && ! test -e "$0/typed"' "$d"
d="$(mui_run submit /x/wl-doc-1.pdf wl-doc-1.pdf)"
t submit_right_location_text_sets_once_types_nothing bash -c 'test "$(wc -l <"$0/settexts")" = 1 && ! test -e "$0/typed"' "$d"
# submit-multi types a folder the same way: settext first, typing only as the fallback
d="$(mui_run submit-multi /x/dir 2)"
t submit_multi_sets_folder_by_settext_and_types_nothing bash -c 'test "$(cat "$0/settexts")" = /x/dir && ! test -e "$0/typed"' "$d"
MUI_SET=fail; d="$(mui_run submit-multi /x/dir 2)"; mui_env
t submit_multi_settext_failure_types_the_folder bash -c 'test "$(cat "$0/typed")" = /x/dir && grep -q "settext failed (rc 1" "$0/log"' "$d"
# submit-multi with the first file's name: after Open the selection must be staged above the composer, like submit
d="$(mui_run submit-multi /x/dir 2 wl-multi1-R.jpg)"
t submit_multi_staged_passes grep -q '^rc=0$' "$d/stdout"
MUI_STG=1; d="$(mui_run submit-multi /x/dir 2 wl-multi1-R.jpg)"; mui_env
t submit_multi_not_staged_fails_names_file_saves_tree bash -c 'grep -q "the staged file wl-multi1-R.jpg is not shown above the composer" "$0/stdout" && grep -q "^rc=1$" "$0/stdout" && test -s "$0/o/17-submit-atspi.txt"' "$d"
MUI_STG=1; d="$(mui_run submit-multi /x/dir 2)"; mui_env
t submit_multi_without_name_is_not_stage_checked grep -q '^rc=0$' "$d/stdout"
MUI_SEL=1; d="$(mui_run submit-multi /x/dir 2 wl-multi1-R.jpg)"; unset MUI_SEL
t submit_multi_short_selection_fails_before_open bash -c 'grep -q "wanted SELECTED 2" "$0/stdout" && grep -q "^rc=1$" "$0/stdout" && test "$(grep -c "^act " "$0/calls")" = 1' "$d"
# without a file name (the sticker flow) nothing is staged-checked, but the location entry is still read back
MUI_UP=0; MUI_STG=1; MUI_LOC=/x/s.png; d="$(mui_run submit /x/s.png)"; mui_env
t submit_without_name_is_not_stage_checked bash -c 'grep -q "^rc=0$" "$0/stdout" && ! grep -q "^has" "$0/calls" && test "$(grep -c "^field" "$0/calls")" = 1 && test "$(wc -l <"$0/settexts")" = 1' "$d"
printf '%s\n' ar/tmp/s.png /x/s.png >"$tmp/seq_s"
MUI_SEQ="$tmp/seq_s"; d="$(mui_run submit /x/s.png)"; mui_env
t submit_without_name_wrong_location_sets_the_path_again bash -c 'test "$(wc -l <"$0/settexts")" = 2 && grep -q "holds \[ar/tmp/s.png\] not the path" "$0/log" && grep -q "holds the path" "$0/log" && grep -q "^rc=0$" "$0/stdout"' "$d"
# send: the staged attachment must be gone after Return
MUI_STG=1; d="$(mui_run send)"; mui_env
t send_attachment_gone_passes bash -c 'grep -q "^rc=0$" "$0/stdout" && grep -q "^input key Return" "$0/inputs"' "$d"
MUI_STG=0; d="$(mui_run send)"; mui_env
t send_attachment_still_staged_fails_and_says_so bash -c 'grep -q "^the staged attachment is still above the composer after Return" "$0" && grep -q "^rc=1$" "$0"' "$d/stdout"
t send_still_staged_saves_tree bash -c 'test -s "$0/o/18-send-atspi.txt"' "$d"
MUI_STG=2; d="$(mui_run send)"; mui_env
t send_tree_unreadable_fails_with_reason bash -c 'grep -q "the app tree could not be read (accessibility tree unavailable (rc 2)" "$0" && grep -q "^rc=1$" "$0"' "$d/stdout"
t mui_no_frame_helper_called test ! -s "$tmp/frames_called"

good_fixtures; rm -f "$tmp/act_mode" "$tmp/field_text"

sec; # ---- last: a run that dies without its verdict names the death (signal) and still ends with one
# verdict line, so the driver never reports a bare SCENARIO=none for a mid-step death. Runs last:
# the two runs add peer events and pid files, and no counter reads them after this block.
good_fixtures
sed 's/^step a_to_b /kill -TERM "$$" ; step a_to_b /' "$scn" >"$(dirname "$scn")/scn-term-mut.sh"
sed 's/^step a_to_b /exit 9 ; step a_to_b /' "$scn" >"$(dirname "$scn")/scn-exit9-mut.sh"
lastT="$(run_scn "$tmp/outT" "$(dirname "$scn")/scn-term-mut.sh")"
lastE="$(run_scn "$tmp/outE" "$(dirname "$scn")/scn-exit9-mut.sh")"
tableT="$(ls -d "$tmp"/outT/scn-*/steps.tsv 2>/dev/null | head -1)"
logT="$(dirname "${tableT:-x}")/scenario.log"
[ -n "${WL_TEST_DEBUG:-}" ] && { echo "lastT=$lastT" >&2; echo "lastE=$lastE" >&2; }
t sigterm_names_signal grep -q 'run ended on SIGTERM' "$logT"
t sigterm_honest_line bash -c 'case "$0" in "SCENARIO: FAIL step="*"table="*"rc=143"*) ;; *) exit 1 ;; esac' "$lastT"
t exit9_honest_line bash -c 'case "$0" in "SCENARIO: FAIL step="*"table="*"rc=9"*) ;; *) exit 1 ;; esac' "$lastE"
t sigterm_room_left bash -c 'grep -q "^room_cleanup" "$0"' "$(dirname "${tableT:-x}")/cleanup.tsv"
t sigterm_processes_gone none_alive "$tmp/sway.pids"

sec; # ---- media_stage_wait over REAL AT-SPI dumps (fixtures next to this test) ----
# purpose: the "chooser is up" check must be a showing node of role `file chooser` in the chooser's app, not any showing node of any
#   other application (run 06820d1f: swaync's notification panels kept the chooser "up" after the dialog had closed).
#   closed fixture = real dump scn-20261205-230428 (portal app empty, swaync showing) + one hand-added barechat "Remove attachment" node;
#   open fixture = real trimmed dump scn-20261205-223343 (portal has the file chooser). Both masked.
#   WL_CHOOSER_SCN=<path> runs the same test against another copy of wl_scenario.sh (the old code, for the falsification run).
# input: $1 fixture file. output: the dir holding "stdout" (the function's output, then "rc=N").
msw_run() {
  local fx="$1" d; d="$(mktemp -d "$tmp/msw.XXXXXX")" || return 1
  { for fn in say chooser_app_re media_staged_needle media_stage_wait; do
      sed -n "/^$fn() {/,/^}/p; /^$fn() { printf/p" "${WL_CHOOSER_SCN:-$scn}"; done; } >"$d/fn.sh"
  (
    out="$d"; sleep() { :; }; sem_tree_save() { : >"$1"; }
    # sem_has stub answering from the dump: SEM_APP_NAME (python re, lookahead ok; empty = the app "barechat"), only showing nodes,
    #   SEM_ROLE equality when set, rc 0 when a kept node's "name\ndescription" matches $1, else 1
    sem_has() {
      SEM_FX="$fx" python3 - "$1" <<'PY'
import os, re, sys
app_re = os.environ.get("SEM_APP_NAME") or "^barechat$"
role = os.environ.get("SEM_ROLE")
rx = re.compile(sys.argv[1], re.I)
app = None
for line in open(os.environ["SEM_FX"], encoding="utf-8"):
    if line.startswith("#") or not line.strip():
        continue
    f = line.rstrip("\n").split("\t") + [""] * 6
    if f[0] == "0":
        app = f[4]
        continue
    if app is None or not re.search(app_re, app, re.I) or "showing" not in f[2].split(","):
        continue
    if role and f[1] != role:
        continue
    if rx.search(f[4] + "\n" + f[5]):
        sys.exit(0)
sys.exit(1)
PY
    }
    # shellcheck source=/dev/null
    . "$d/fn.sh"
    media_stage_wait wl-doc-1.pdf; echo "rc=$?"
  ) >"$d/stdout" 2>&1
  echo "$d"
}
d="$(msw_run "$here/test_wl_chooser_closed.atspi.txt")"
t stage_wait_closed_dialog_with_swaync_showing_passes bash -c 'grep -q "^rc=0$" "$0" && ! grep -q "still open" "$0"' "$d/stdout"
d="$(msw_run "$here/test_wl_chooser_open.atspi.txt")"
t stage_wait_open_dialog_is_still_open bash -c 'grep -q "the file dialog is still open after the path and Return; " "$0" && grep -q "^rc=1$" "$0"' "$d/stdout"

sec; # ---- join_a waits (bounded, real seconds) for the invite row's Accept node before the one-shot act ----
accrun() { # accrun <name> <acc_has_miss content> [flag file name in $tmp]: a full run; sets acc_last, acc_log, acc_tbl, acc_secs
  clean_run; printf '%s\n' "$2" >"$tmp/acc_has_miss"; [ -z "${3:-}" ] || : >"$tmp/$3"
  local t0=$SECONDS; acc_last="$(run_scn "$tmp/out_$1")"; acc_secs=$((SECONDS - t0))
  acc_tbl="$(ls -dt "$tmp"/out_$1/scn-*/steps.tsv | head -1)"; acc_log="$(dirname "$acc_tbl")/scenario.log"
}
accrun accwait 2
t accept_late_node_run_passes_join_a bash -c 'grep -q "^join_a	OK" "$0"' "$acc_tbl"
t accept_late_node_polled_three_times test "$(wc -l <"$tmp/acc_has_hits")" = 3
t accept_late_node_act_called_once_after test "$(grep -c '^sem act .*принять' "$ev")" = 1
accrun accnever 99999 act_miss_accept
t accept_never_fails_join_a test "${acc_last%% table=*}" = "SCENARIO: FAIL step=join_a"
t accept_never_keeps_act_reason bash -c 'grep -q "^join_a	FAIL.*Accept button of the invite row" "$0"' "$acc_tbl"
t accept_never_act_called_once test "$(grep -c '^sem act .*принять' "$ev")" = 1
t accept_never_wait_ends_in_real_bound bash -c 'test "$1" -ge 14 && test "$1" -le 40' x "$acc_secs"
t accept_never_wait_logged bash -c 'grep -q "waited 1[0-9]s for it" "$0"' "$acc_log"
clean_run; printf 'принять:1\n' >"$tmp/sem_down_nth"; : >"$tmp/sem_down_hits"
acc_last="$(run_scn "$tmp/out_accdown")"; acc_tbl="$(ls -dt "$tmp"/out_accdown/scn-*/steps.tsv | head -1)"
t accept_tree_unreadable_fails_join_a test "${acc_last%% table=*}" = "SCENARIO: FAIL step=join_a"
t accept_tree_unreadable_reason bash -c 'grep -q "^join_a	FAIL.*accessibility tree unavailable (rc 2)" "$0" && ! grep -q "Accept button of the invite row" "$0"' "$acc_tbl"
t accept_tree_unreadable_no_act test "$(grep -c '^sem act .*принять' "$ev")" = 0
clean_run


sec; # ---- agent chat steps (7b): the fake app models the Custom provider against the REAL tool/scenario/agent_stub.py ----
# A multi-line frame: the tree stub greps `^` needles per line, so each node is a line.
nl=$'\n'
CUST="custom (openai-compatible)"
MASK="stu••••••ab12"
af() { f "$1" "$2"; }
agent_fixtures() {
  local pre
  for pre in agent-0 agent-1 agent-2 agent-3 agent-two agent-effort agent-search agent-return agent-f-stubfree agent-f-stubfree-chat; do af "$pre-list" "search rooms${nl}ai agent"; done
  for pre in agent-setup agent-restart agent-f-stubfree; do
    af "$pre-user-settings" "app settings"
    af "$pre-app-settings" "ai agents / api key"
    af "$pre-agent-page" "$CUST${nl}openrouter"
  done
  af agent-setup-row "base url${nl}api key${nl}$CUST"
  af agent-setup-saved "$MASK${nl}replace key${nl}$CUST"
  af agent-restart-entry "search rooms${nl}ai agent"
  af agent-restart-masked "$MASK${nl}replace key${nl}$CUST"
  af agent-restart-base "base url http://127.0.0.1:@APORT@/v1${nl}$CUST"
  af agent-pick-chat "$CUST · stub-free-a${nl}message the agent"
  af agent-pick-dialog "choose model${nl}stub-free-a${nl}stub-free-b"
  af agent-pick-done "$CUST · stub-free-b${nl}message the agent"
  af agent-reply "$CUST · stub-free-b${nl}message the agent${nl}STUB-REPLY stub-free-b @AGSHA@"
  af agent-chat-restart-open "$CUST · stub-free-b${nl}message the agent"
  af agent-chat-restart-chip "$CUST · stub-free-b${nl}message the agent${nl}history loading"
  af agent-chat-restart-history "$CUST · stub-free-b${nl}STUB-REPLY stub-free-b @AGSHA@${nl}history restored"
  # the new steps (after agent_chat_restart): the chat as the user sees it
  af agent-switch-dialog "choose model${nl}stub-free-a${nl}stub-free-b${nl}stub-gone"
  af agent-switch-chip "$CUST · stub-free-a${nl}message the agent"
  af agent-switch-reply "$CUST · stub-free-a${nl}STUB-REPLY stub-free-b @AGSHA@${nl}STUB-REPLY stub-free-a @H_SW@"
  af agent-gone-dialog "choose model${nl}stub-free-a${nl}stub-free-b${nl}stub-gone"
  af agent-gone-chip "$CUST · stub-gone${nl}message the agent"
  af agent-gone-error "$CUST · stub-gone${nl}the service returned an error (http 404). try again later."
  af agent-back-dialog "choose model${nl}stub-free-a${nl}stub-free-b${nl}stub-gone"
  af agent-gone-back "$CUST · stub-free-a${nl}message the agent"
  af agent-badkey-error "$CUST · stub-free-a${nl}the api key was rejected. check or replace it in settings."
  af agent-badkey-ok "$CUST · stub-free-a${nl}STUB-REPLY stub-free-a @H_KO@"
  af agent-net-error "$CUST · stub-free-a${nl}network error. check your connection and try again."
  af agent-net-ok "$CUST · stub-free-a${nl}STUB-REPLY stub-free-a @H_NO@"
  af agent-two-empty "say hello to your agent.${nl}message the agent"
  af agent-two-chip "$CUST · stub-free-a${nl}say hello to your agent."
  af agent-two-dialog "choose model${nl}stub-free-a${nl}stub-free-b${nl}stub-gone"
  af agent-two-pick "$CUST · stub-free-b${nl}say hello to your agent."
  af agent-two-reply "$CUST · stub-free-b${nl}STUB-REPLY stub-free-b @H_TW@"
  af agent-two-reopen "$CUST · stub-free-b${nl}STUB-REPLY stub-free-b @H_TW@"
  af agent-two-kept "$CUST · stub-free-b${nl}STUB-REPLY stub-free-b @H_TW@"
  af agent-effort-picker "choose model${nl}reasoning effort${nl}default${nl}stub-free-b"
  af agent-effort-menu "default${nl}low${nl}high${nl}very high"
  af agent-effort-reopen "$CUST · stub-free-b${nl}message the agent"
  af agent-effort-kept "choose model${nl}reasoning effort${nl}high${nl}stub-free-b"
  af agent-effort-reply "$CUST · stub-free-b${nl}STUB-REPLY stub-free-b @H_EF@"
  af agent-search-typed "0 rooms match \"ai agent\"${nl}search rooms"
  af agent-search-cleared "search rooms${nl}ai agent"
  af agent-search-open "$CUST · stub-free-b${nl}message the agent"
  af agent-return-search "@ROOM@ 1 комната соответствует @ROOM@"
  af agent-return-chat "@ROOM@ hello-from-a-@RUN@ hello-from-b-@RUN@ сообщение agent-return"
  # the free-model leg (one entry in a test spec)
  af agent-f-stubfree-row "api key${nl}openrouter"
  af agent-f-stubfree-saved "replace key"
  af agent-f-stubfree-chat-open "$CUST · stub-free-a"
  af agent-f-stubfree-picker "choose model$nl$CUST · stub-free-a"
  af agent-f-stubfree-dialog "choose model${nl}free-m"
  af agent-f-stubfree-reply "Reply with exactly this token: AGENT-OK-$RUN-stubfree${nl}AGENT-OK-$RUN-stubfree"
}

agent_tbl() { ls -dt "$tmp"/$1/scn-*/steps.tsv 2>/dev/null | head -1; }
agent_key() { cat "$(dirname "$(agent_tbl "$1")")/agent-key.txt" 2>/dev/null; }
sec; # ---- 16: the agent steps, a good run ----
clean_run; agent_fixtures; agent_env=(WL_AGENT=1); : >"$tmp/stdin"; : >"$tmp/sem.calls"
lastA="$(run_scn "$tmp/out_ag")"; tblA="$(agent_tbl out_ag)"; keyA="$(agent_key out_ag)"
[ -n "${WL_TEST_DEBUG:-}" ] && { echo "lastA=$lastA" >&2; cat "$tblA" >&2; tail -8 "$tmp/stderr" >&2; }
t agent_run_passes test "${lastA%% table=*}" = "SCENARIO: OK steps=28"
t agent_steps_in_order test "$(cut -f1 "$tblA" | tr '\n' ' ')" = "leftover_start start_a login_a invite_a join_a room_state b_to_a a_to_b edit next_after_edit restart_a restart_chat agent_setup agent_restart agent_pick_model agent_reply agent_chat_restart agent_switch_mid_chat agent_model_missing agent_bad_key agent_no_network agent_two_chats agent_effort_restart agent_search agent_return net_down net_up send_after recv_after leftover_end "
t agent_rows_ok bash -c '! grep -P "^agent_" "$0" | cut -f2 | grep -qv OK' "$tblA"
t agent_frames_distinct bash -c 'test "$(cut -f3 "$0" | grep . | sort | uniq | wc -l)" = "$(cut -f3 "$0" | grep -c .)"' "$tblA"
t agent_key_is_random_and_long test "${#keyA}" -ge 16
t agent_key_file_mode_600 test "$(stat -c %a "$(dirname "$tblA")/agent-key.txt")" = 600
t agent_key_typed_through_stdin grep -qF -- "$keyA" "$tmp/stdin"
t agent_key_not_in_argv bash -c '! grep -qF -- "$0" "$1" "$2"' "$keyA" "$ev" "$tmp/sem.calls"
t agent_key_nowhere_in_the_run_dir bash -c '! grep -rlF --exclude=agent-key.txt -- "$0" "$1"' "$keyA" "$(dirname "$tblA")"
t agent_stub_saw_the_key_and_model bash -c 'grep -q "^POST /v1/chat/completions model=stub-free-b status=200" "$0/agent-stub.log" && grep -q "^GET /v1/models model=- status=200" "$0/agent-stub.log"' "$(dirname "$tblA")"
t agent_stub_log_has_no_key bash -c '! grep -qF -- "$0" "$1/agent-stub.log"' "$keyA" "$(dirname "$tblA")"
aportA="$(sed -n 's/^PORT //p' "$(dirname "$tblA")/agent-stub.out")"
t agent_stub_gone_after_the_run bash -c '! (exec 3<>"/dev/tcp/127.0.0.1/$0") 2>/dev/null' "$aportA"
t agent_no_frame_helper test ! -s "$tmp/frames_called"
t agent_acts_by_semantics_only bash -c 'grep -q "^sem act --regex --pid [0-9]* \^(save key|сохранить ключ)" "$0" && ! grep -q "^swaymsg.*cursor" "$0"' "$ev"
# the new steps in the good run: the stub is where each claim is checked
dA="$(dirname "$tblA")"
t agent_new_stub_saw_one_401 test "$(grep -c '^POST /v1/chat/completions model=stub-free-a status=401' "$dA/agent-stub.log")" = 1
t agent_new_stub_saw_two_404_for_gone test "$(grep -c '^POST /v1/chat/completions model=stub-gone status=404' "$dA/agent-stub.log")" = 2
t agent_new_stub_answered_after_restart_on_same_port bash -c 'test "$(grep -c "^POST /v1/chat/completions model=stub-free-a status=200" "$0/agent-stub.log")" -ge 3 && test "$(grep -c "^PORT " "$0/agent-stub.out")" = 1' "$dA"
t agent_new_each_conversation_its_model bash -c 'test "$(grep -c "model=stub-free-b effort=- status=200" "$0/agent-stub.detail")" -ge 2 && grep -q "model=stub-free-b effort=high status=200" "$0/agent-stub.detail"' "$dA"
t agent_new_no_deny_file_left test ! -e "$dA/agent-deny"
t agent_new_every_row_has_a_reason bash -c 'for s in agent_switch_mid_chat agent_model_missing agent_bad_key agent_no_network agent_two_chats agent_effort_restart agent_search; do grep -q "^$s	OK	[^	]*	.\{20,\}" "$0" || exit 1; done' "$tblA"
t agent_new_key_not_in_stub_detail bash -c '! grep -qF -- "$0" "$1/agent-stub.detail"' "$keyA" "$dA"
agent_fail() { # agent_fail <tag> <step> <reason ERE> <frame> <text>: one frame changed, the run must fail at that step with that reason
  clean_run; agent_fixtures; agent_env=(WL_AGENT=1); af "$4" "$5"
  local l tb; l="$(run_scn "$tmp/out_$1")"; tb="$(agent_tbl out_$1)"
  t "new_$1_fails" test "${l%% table=*}" = "SCENARIO: FAIL step=$2"
  # the reason is column 4 only: a 5th ms column (or none, old rows) must not move a `$` anchor of the ERE
  t "new_$1_reason" bash -c 'awk -F"\t" -v s="$0" '"'"'$1==s && $2=="FAIL"{print $4}'"'"' "$2" | grep -Eq "$1"' "$2" "$3" "$tb"
}
sec; # agent_switch_mid_chat   (each agent_fail group below is independent: clean_run + its own out dir, so they are shard units)
agent_fail sw_old_gone agent_switch_mid_chat "earlier stub-free-b reply is gone" agent-switch-reply "$CUST · stub-free-a${nl}STUB-REPLY stub-free-a @H_SW@"
agent_fail sw_old_model agent_switch_mid_chat "no reply .STUB-REPLY stub-free-a" agent-switch-reply "$CUST · stub-free-a${nl}STUB-REPLY stub-free-b @AGSHA@${nl}STUB-REPLY stub-free-b @H_SW@"
agent_fail sw_chip agent_switch_mid_chat "chip does not show stub-free-a" agent-switch-chip "$CUST · stub-free-b"
sec; # agent_model_missing: no error text, the spinner instead, the error with the spinner
agent_fail gone_silent agent_model_missing "no visible error about a model the provider answers 404 for \(HTTP 404\) within 30 s$" agent-gone-error "$CUST · stub-gone${nl}message the agent"
agent_fail gone_spinner agent_model_missing "spinner is still shown: endless wait" agent-gone-error "$CUST · stub-gone${nl}the agent is working…"
agent_fail gone_wrong_error agent_model_missing "no visible error about a model" agent-gone-error "$CUST · stub-gone${nl}network error. check your connection and try again."
agent_fail gone_error_and_spinner agent_model_missing "spinner is still there: the composer stays busy" agent-gone-error "the service returned an error (http 404). try again later.${nl}the agent is working…"
agent_fail gone_not_listed agent_model_missing "model picker did not list stub-gone" agent-gone-dialog "choose model${nl}stub-free-a${nl}stub-free-b"
sec; # agent_bad_key
agent_fail key_silent agent_bad_key "no visible error about the API key" agent-badkey-error "$CUST · stub-free-a"
agent_fail key_spinner agent_bad_key "spinner is still shown" agent-badkey-error "the agent is working…"
agent_fail key_stuck agent_bad_key "no reply .STUB-REPLY stub-free-a [0-9a-f]{8}. after the stub accepts the key again" agent-badkey-ok "$CUST · stub-free-a"
sec; # agent_no_network
agent_fail net_silent agent_no_network "no visible error about the network" agent-net-error "$CUST · stub-free-a"
agent_fail net_spinner agent_no_network "spinner is still shown" agent-net-error "the agent is working…"
agent_fail net_stuck agent_no_network "no reply .STUB-REPLY stub-free-a [0-9a-f]{8}. after the stub is back on the same port" agent-net-ok "$CUST · stub-free-a"
sec; # the stub cannot come back on the same port (a stub copy that refuses a fixed port, as if the port were taken)
clean_run; agent_fixtures; agent_env=(WL_AGENT=1)
mv "$tmp/repo/tool/scenario/agent_stub.py" "$tmp/repo/tool/scenario/agent_stub_real.py"
cat >"$tmp/repo/tool/scenario/agent_stub.py" <<'W'
import os, subprocess, sys
here = os.path.dirname(os.path.abspath(__file__))
a = sys.argv[1:]
if a[a.index("--port") + 1] != "0":
    sys.stderr.write("Address already in use\n"); sys.exit(1)
os.execv(sys.executable, [sys.executable, os.path.join(here, "agent_stub_real.py")] + a)
W
lastN="$(run_scn "$tmp/out_nr")"
rm "$tmp/repo/tool/scenario/agent_stub.py"; mv "$tmp/repo/tool/scenario/agent_stub_real.py" "$tmp/repo/tool/scenario/agent_stub.py"
t new_no_restart_fails test "${lastN%% table=*}" = "SCENARIO: FAIL step=agent_no_network"
t new_no_restart_reason grep -Eq "^agent_no_network	FAIL	[^	]*	.*did not restart on port [0-9]+" "$(agent_tbl out_nr)"
t new_no_restart_net_error_was_seen bash -c 'grep -q "^agent_bad_key	OK" "$0"' "$(agent_tbl out_nr)"
sec; # agent_two_chats
agent_fail two_not_empty agent_two_chats "not empty after Clear conversation" agent-two-empty "message the agent"
agent_fail two_not_kept agent_two_chats "chip is not stub-free-b with its reply" agent-two-kept "$CUST · stub-free-a"
agent_fail two_no_reply agent_two_chats "no reply .STUB-REPLY stub-free-b [0-9a-f]{8}. in the new conversation" agent-two-reply "$CUST · stub-free-b"
sec; # agent_effort_restart
agent_fail eff_none agent_effort_restart "offers no Reasoning effort control" agent-effort-picker "choose model${nl}stub-free-b"
agent_fail eff_lost agent_effort_restart "effort was not kept" agent-effort-kept "choose model${nl}reasoning effort${nl}default${nl}stub-free-b"
clean_run; agent_fixtures; agent_env=(WL_AGENT=1); echo 1 >"$tmp/agent_effort_off"
lastE="$(run_scn "$tmp/out_eoff")"; rm -f "$tmp/agent_effort_off"
t new_eff_not_sent_fails test "${lastE%% table=*}" = "SCENARIO: FAIL step=agent_effort_restart"
t new_eff_not_sent_reason grep -Eq "^agent_effort_restart	FAIL	[^	]*	.*did not carry reasoning_effort=high" "$(agent_tbl out_eoff)"
sec; # agent_search
agent_fail srch_row_listed agent_search "agent row is still listed while searching" agent-search-typed "0 rooms match \"ai agent\"${nl}ai agent"
agent_fail srch_not_applied agent_search "search summary for .ai agent. is not shown" agent-search-typed "search rooms"
agent_fail srch_not_back agent_search "not back in the chat list after the search is cleared" agent-search-cleared "search rooms"
sec; # ---- 17: WL_AGENT=0 leaves no agent row and starts no stub ----
clean_run; agent_fixtures; agent_env=(WL_AGENT=0)
lastA0="$(run_scn "$tmp/out_ag0")"; tblA0="$(agent_tbl out_ag0)"
t agent_off_passes test "${lastA0%% table=*}" = "SCENARIO: OK steps=15"
t agent_off_no_agent_rows bash -c '! grep -q "^agent_" "$0"' "$tblA0"
t agent_off_no_stub_files bash -c 'test ! -e "$0/agent-stub.log" && test ! -e "$0/agent-key.txt"' "$(dirname "$tblA0")"
sec; # ---- 18: falsification (c): the masked key is not shown after the restart -> agent_restart FAIL ----
clean_run; agent_fixtures; agent_env=(WL_AGENT=1); af agent-restart-masked "replace key${nl}$CUST"
lastA1="$(run_scn "$tmp/out_ag1")"; tblA1="$(agent_tbl out_ag1)"
t agent_restart_no_mask_fails test "${lastA1%% table=*}" = "SCENARIO: FAIL step=agent_restart"
t agent_restart_no_mask_reason bash -c 'grep -q "^agent_restart	FAIL.*masked key not shown after restart" "$0"' "$tblA1"
t agent_restart_no_mask_setup_ok bash -c 'grep -q "^agent_setup	OK" "$0"' "$tblA1"
# the list asking for a key again after the restart is also agent_restart
clean_run; agent_fixtures; agent_env=(WL_AGENT=1); af agent-restart-entry "search rooms${nl}ai agent${nl}add an api key to chat with the agent"
lastA1b="$(run_scn "$tmp/out_ag1b")"
t agent_restart_asks_key_again_fails test "${lastA1b%% table=*}" = "SCENARIO: FAIL step=agent_restart"
# the base was lost
clean_run; agent_fixtures; agent_env=(WL_AGENT=1); af agent-restart-base "base url${nl}$CUST"
lastA1c="$(run_scn "$tmp/out_ag1c")"
t agent_restart_base_lost_fails test "${lastA1c%% table=*}" = "SCENARIO: FAIL step=agent_restart"
sec; # ---- 19: the reply names another model -> agent_reply FAIL ----
clean_run; agent_fixtures; agent_env=(WL_AGENT=1); af agent-reply "$CUST · stub-free-b${nl}STUB-REPLY stub-free-a @AGSHA@"
lastA2="$(run_scn "$tmp/out_ag2")"; tblA2="$(agent_tbl out_ag2)"
t agent_wrong_model_reply_fails test "${lastA2%% table=*}" = "SCENARIO: FAIL step=agent_reply"
t agent_wrong_model_reason bash -c 'grep -q "^agent_reply	FAIL.*no reply .STUB-REPLY stub-free-b" "$0"' "$tblA2"
# the screen is right but the app sent another model (the stub log is the second witness)
clean_run; agent_fixtures; agent_env=(WL_AGENT=1); echo stub-free-a >"$tmp/agent_model_force"
lastA2b="$(run_scn "$tmp/out_ag2b")"; rm -f "$tmp/agent_model_force"
t agent_sent_other_model_fails test "${lastA2b%% table=*}" = "SCENARIO: FAIL step=agent_reply"
t agent_sent_other_model_reason bash -c 'grep -q "^agent_reply	FAIL.*stub log has no accepted request for model stub-free-b" "$0"' "$(agent_tbl out_ag2b)"
# the model list never asked for -> agent_pick_model
clean_run; agent_fixtures; agent_env=(WL_AGENT=1); af agent-pick-chat "$CUST · stub-free-a${nl}message the agent"
sed -i 's/\*" · "\*) python3/*" ·· "*) python3/' "$tmp/bin/sem"
lastA3="$(run_scn "$tmp/out_ag3")"
sed -i 's/\*" ·· "\*) python3/*" · "*) python3/' "$tmp/bin/sem"
t agent_no_model_list_request_fails test "${lastA3%% table=*}" = "SCENARIO: FAIL step=agent_pick_model"
sec; # ---- 20: after a failure in the agent block nothing is left running (stub, app) ----
t agent_fail_stub_port_closed bash -c '! (exec 3<>"/dev/tcp/127.0.0.1/$0") 2>/dev/null' "$(sed -n 's/^PORT //p' "$(dirname "$tblA2")/agent-stub.out")"
t agent_fail_app_gone none_alive "$tmp/app.pids"
sec; # ---- 21: the free-model leg: absent keys file = no rows; present = the row, the key only on stdin ----
cat >"$tmp/free_spec.json" <<J
[{"provider":"stubfree","title":"OpenRouter","model":"free-m","env":"STUBFREE_KEY"}]
J
FREEKEY="free-Key-$RANDOM$RANDOM-zq9"
printf 'OTHER=nope\nSTUBFREE_KEY=%s\n' "$FREEKEY" >"$tmp/keys.env"
clean_run; agent_fixtures; agent_env=(WL_AGENT=1 WL_AGENT_FREE_SPEC="$tmp/free_spec.json" WL_AGENT_KEYS_FILE="$tmp/absent.env")
lastF0="$(run_scn "$tmp/out_fr0")"
t free_no_keys_file_no_row bash -c '! grep -q "^agent_free_" "$0"' "$(agent_tbl out_fr0)"
t free_no_keys_file_still_ok test "${lastF0%% table=*}" = "SCENARIO: OK steps=28"
clean_run; agent_fixtures; : >"$tmp/stdin"; : >"$tmp/sem.calls"; agent_env=(WL_AGENT=1 WL_AGENT_FREE_SPEC="$tmp/free_spec.json" WL_AGENT_KEYS_FILE="$tmp/keys.env")
lastF1="$(run_scn "$tmp/out_fr1")"; tblF1="$(agent_tbl out_fr1)"
[ -n "${WL_TEST_DEBUG:-}" ] && { echo "lastF1=$lastF1" >&2; cat "$tblF1" >&2; tail -8 "$tmp/stderr" >&2; }
t free_leg_passes test "${lastF1%% table=*}" = "SCENARIO: OK steps=29"
t free_leg_row_is_ok bash -c 'grep -q "^agent_free_stubfree	OK" "$0"' "$tblF1"
t free_key_on_stdin_only grep -qF -- "$FREEKEY" "$tmp/stdin"
t free_key_not_in_argv bash -c '! grep -qF -- "$0" "$1" "$2"' "$FREEKEY" "$ev" "$tmp/sem.calls"
t free_key_not_in_run_dir bash -c '! grep -rlF -- "$0" "$1"' "$FREEKEY" "$(dirname "$tblF1")"
t free_key_not_in_table bash -c '! grep -qF -- "$0" "$1"' "$FREEKEY" "$tblF1"
# no reply carrying the token -> the free step fails
clean_run; agent_fixtures; agent_env=(WL_AGENT=1 WL_AGENT_FREE_SPEC="$tmp/free_spec.json" WL_AGENT_KEYS_FILE="$tmp/keys.env"); af agent-f-stubfree-reply "Reply with exactly this token: AGENT-OK-$RUN-stubfree"
lastF2="$(run_scn "$tmp/out_fr2")"
t free_no_reply_fails test "${lastF2%% table=*}" = "SCENARIO: FAIL step=agent_free_stubfree"
# a keys file without the named line
printf 'OTHER=nope\n' >"$tmp/keys2.env"
clean_run; agent_fixtures; agent_env=(WL_AGENT=1 WL_AGENT_FREE_SPEC="$tmp/free_spec.json" WL_AGENT_KEYS_FILE="$tmp/keys2.env")
lastF3="$(run_scn "$tmp/out_fr3")"
t free_missing_key_line_fails test "${lastF3%% table=*}" = "SCENARIO: FAIL step=agent_free_stubfree"
agent_env=(WL_AGENT=0)
clean_run

# the gates lane (WL_GATES=1, the Linux verdict) takes over by sourcing wl_gates.sh and exits there: every function its
# media part calls must be defined by then. media_offline_steps types the offline text with send_a; a send_a defined
# after the hand-over is "command not found" inside the lane. A copy of the repo whose wl_gates.sh only lists which of
# those functions exist, then ends the run.
mkdir -p "$tmp/repog"; cp -r "$tmp/repo/." "$tmp/repog/"
cat >"$tmp/repog/tool/linux/wl_gates.sh" <<'G'
for f in send_a media_recv_steps media_send_steps media_send_large_steps media_offline_steps; do
  type "$f" >/dev/null 2>&1 && printf '%s\n' "$f" >>"$WL_OUT/gates_fns"
done
verdict_printed=1; done_flag=1; printf 'SCENARIO: OK steps=%s table=%s\n' "$steps" "$table"; exit 0
G
good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"; mkdir -p "$tmp/outg"
lastg="$(export WL_GATES=1; run_scn "$tmp/outg" "$tmp/repog/tool/linux/wl_scenario.sh")"
t gates_handover_reached test "${lastg#SCENARIO: OK}" != "$lastg"
t gates_handover_has_every_media_function test "$(tr '\n' ' ' <"$tmp/outg/gates_fns" 2>/dev/null)" = "send_a media_recv_steps media_send_steps media_send_large_steps media_offline_steps "
clean_run

sec; # ---- stale-device prune (shared stand_prep.py, stubbed): runs before the first setup step; its failure changes no verdict ----
cat >"$tmp/prep" <<S
#!/bin/sh
echo "prune \$*" >>"$ev"
if [ -e "$tmp/prune_fail" ]; then echo "peer prune account1: failed rc=1 boom"; exit 1; fi
echo "peer prune account1: deleted 3 of 5 listed"
S
chmod +x "$tmp/prep"
clean_run; rm -f "$tmp/prune_fail"; mkdir -p "$tmp/outp1"
lastp1="$(export WL_PREP_CMD="$tmp/prep"; run_scn "$tmp/outp1")"
t prune_run_ok test "${lastp1%% table=*}" = "SCENARIO: OK steps=15"
t prune_before_setup test "$(grep -n -m1 '^prune ' "$ev" | cut -d: -f1)" = 1
t prune_names_both_accounts grep -q '^prune prune bc_lin_fixa bc_lin_fixb$' "$ev"
clean_run; : >"$tmp/prune_fail"; mkdir -p "$tmp/outp2"
lastp2="$(export WL_PREP_CMD="$tmp/prep"; run_scn "$tmp/outp2")"
t prune_fail_same_verdict test "${lastp2%% table=*}" = "SCENARIO: OK steps=15"
rm -f "$tmp/prune_fail"
clean_run

fin
