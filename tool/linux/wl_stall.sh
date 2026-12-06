# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_WL_STALL
# purpose: stall_dump, the measuring function that captures what the app's threads are doing when an accessibility
#   tree read has just timed out, and crash_dump, which records what the system kept about the app's death when its
#   process is gone.
# intent: It lives in its own file so that wl_scenario.sh has it from its first line (the login phase, before
#   wl_gates.sh is sourced) and wl_gates.sh still works standalone; it only measures, the app is not touched.
# context: Sourced by wl_scenario.sh and wl_gates.sh; media_send_steps exports it (export -f) to the bash children that run
#   the media actions. Uses the globals out, STAND_WL_RUN and the say function.
# END_WL_STALL

# purpose: Capture what the app's threads are doing while its accessibility tree read has just timed out (the UI isolate
#   stalls ~25 s = the D-Bus call timeout; the native stack names the blocking call). A measuring tool only, the app is not touched.
#   input: $1 the step name. The pid is the one tree_read passes to wl_semantics.py (STAND_WL_RUN/app.pid of the current side).
#   output: file $out/stall-<step>-<n>.txt (n = 1, 2, ... never overwritten) with the time and pid, one line per thread
#   (tid, comm, state, wchan, readable without ptrace) and a native stack (gdb, else eu-stack, else a "no stack tool" line;
#   a tool that fails, e.g. ptrace refused, leaves its output in the file as it is: that is the measurement); log line
#   "stall_dump step=<step> file=<name> stack=<gdb|eu-stack|none>". Return 0 always.
#   sideEffects: attaches gdb to the app for up to 20 s; WL_STALL_DUMP=0 turns it off (default on); at most
#   WL_STALL_DUMP_MAX (default 3) dumps per run, counted as the stall-*.txt files in $out so the cap also holds across
#   the exported children.
stall_dump() {
  local step="${1:-step}" pid f k=1 tool=none d
  [ "${WL_STALL_DUMP:-1}" = 0 ] && return 0
  [ -n "${out:-}" ] || return 0
  [ "$(find "$out" -maxdepth 1 -name 'stall-*.txt' 2>/dev/null | wc -l)" -ge "${WL_STALL_DUMP_MAX:-3}" ] && return 0
  pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)" || true
  while [ -e "$out/stall-$step-$k.txt" ]; do k=$((k + 1)); done
  f="$out/stall-$step-$k.txt"
  {
    echo "== time/pid"; date -u +%FT%T.%3NZ || true; echo "pid=$pid"
    echo "== threads (tid comm state wchan)"
    for d in /proc/${pid:-0}/task/*; do
      [ -d "$d" ] || continue
      echo "tid $(basename "$d") comm=$(cat "$d/comm" 2>/dev/null || true) state=$(cut -d' ' -f3 "$d/stat" 2>/dev/null || true) wchan=$(cat "$d/wchan" 2>/dev/null || true)"
    done
    echo "== native stack"
    if command -v gdb >/dev/null 2>&1; then
      timeout 20 gdb -p "${pid:-0}" -batch -nx -ex 'set pagination off' -ex 'thread apply all bt 40' 2>&1 || true
    elif command -v eu-stack >/dev/null 2>&1; then
      timeout 20 eu-stack -p "${pid:-0}" 2>&1 || true
    else
      echo "no stack tool (gdb, eu-stack) on this host"
    fi
  } >"$f" 2>&1 || true
  if command -v gdb >/dev/null 2>&1; then tool=gdb; elif command -v eu-stack >/dev/null 2>&1; then tool=eu-stack; fi
  say "stall_dump step=$step file=$(basename "$f") stack=$tool" || true
  return 0
}

# purpose: Record what the system kept about the app's death when its process is gone (a crash: the 06.12
#   scn-20261206-074939 repeat case left the main thread in wchan=do_coredump and gdb found no process).
#   A measuring tool only. input: none; the pid is STAND_WL_RUN/app.pid of the current side.
#   output: file $out/crash-<pid>.txt (once per pid) with the time, the pid, the session state (parent_socket=present|gone
#   for STAND_WL_PARENT, nested_sway=alive|gone|unknown for STAND_WL_RUN/sway.pid) and `coredumpctl info <pid>` (signal,
#   executable, the stack systemd-coredump took), polled up to WL_CRASH_WAIT tries 2 s apart (default 10) until it
#   names a Signal, since the core is still being written right after the death; "no coredumpctl on this host" when
#   the tool is missing; its own error text is the measurement otherwise. Log line "crash_dump pid=<pid> file=<name>".
#   Nothing when the process is alive, the pid is unknown or $out is unset. Return 0 always.
crash_dump() {
  local pid f i info sp sw
  [ -n "${out:-}" ] || return 0
  pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)" || return 0
  case "$pid" in ''|*[!0-9]*) return 0 ;; esac
  kill -0 "$pid" 2>/dev/null && return 0
  f="$out/crash-$pid.txt"; [ -e "$f" ] && return 0
  {
    echo "== time/pid"; date -u +%FT%T.%3NZ || true; echo "pid=$pid"
    # the session around the app: a dead parent display or nested sway means the environment went first
    echo "== session"
    sp="${STAND_WL_PARENT:-}"; case "$sp" in /*) ;; *) sp="$STAND_WL_RUN/xdg/$sp" ;; esac
    [ -S "$sp" ] && echo "parent_socket=present" || echo "parent_socket=gone"
    sw="$(cat "$STAND_WL_RUN/sway.pid" 2>/dev/null)"
    case "$sw" in ''|*[!0-9]*) echo "nested_sway=unknown" ;; *) kill -0 "$sw" 2>/dev/null && echo "nested_sway=alive" || echo "nested_sway=gone" ;; esac
    echo "== coredumpctl info"
    if command -v coredumpctl >/dev/null 2>&1; then
      i=0
      while :; do
        info="$(timeout 15 coredumpctl info "$pid" --no-pager 2>&1)" || true
        i=$((i + 1))
        case "$info" in *Signal:*) break ;; esac
        [ "$i" -ge "${WL_CRASH_WAIT:-10}" ] && break
        sleep 2
      done
      printf '%s\n' "$info"
    else
      echo "no coredumpctl on this host"
    fi
  } >"$f" 2>&1 || true
  say "crash_dump pid=$pid file=$(basename "$f")" || true
  return 0
}
