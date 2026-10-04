<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
#
# Regression manifest — console scenarios S0–S10
#
# One line per scenario: the command the runner issues and what the command
# must print. The commands are not written out by hand — they are the calls in
# run_scenarios.sh, which is the single repeatable entry point. This file says
# what to look at when a run goes red, and nothing else.
#
# Repeatable command:
#   export BARECHAT_HS=http://<stand-host>:<port>
#   export no_proxy='*' NO_PROXY='*'
#   bash tool/console/run_scenarios.sh
#
# The runner exits non-zero unless every call printed `"ok":true` (23 of them),
# so the summary line at the end of the log is the check, not the labels.
#
# Baseline this manifest was written against: the run of 23:25 on 2026-10-04,
# two consecutive runs, EXIT_RC=0, ok:true = 23, zero steps without ok:true.
# Names below are STAMP-derived and therefore differ on every run — the
# expected outputs below are patterns, never literals.

| # | command (as the runner issues it) | expected output |
|---|---|---|
| S0 | `bc_console versions` | `"http":200,"ok":true` and a non-empty `versions` array |
| S1 | `bc_console register <user> <pass> --device-id CONSOLE1` | `"ok":true,"op":"register"` with `session.user_id` and `session.device_id` |
| S2 | `bc_console login <user> <pass> --device-id CONSOLE1` | `"ok":true,"op":"login"`, same `user_id` as S1 |
| S3 | `bc_console create-room <user> <pass> --device-id CONSOLE1 "<room>" --encrypt` | `"ok":true,"op":"create-room"`, `"encrypted":true`, a `room_id` |
| S4 | `bc_console send <user> <pass> --device-id CONSOLE1 <room_id> "hello from bc-console <stamp>"` | `"ok":true,"op":"send"` with an `event_id` |
| S5 | `bc_console sync <user> <pass> --device-id CONSOLE1` | `"ok":true,"op":"sync"`, the S3 `room_id` in `joined_rooms`, a `next_batch` token |
| S6 | `bc_console timeline <user> <pass> --device-id CONSOLE1 <room_id> 10` | `"ok":true,"op":"timeline"`, `"count":1`, one `m.room.message` whose `body` is the S4 text |
| S7 | `bc_console e2ee-status <user> <pass> --device-id CONSOLE1` | `"ok":true,"op":"e2ee-status"` with `own_device_id` and `own_devices_known` |
| S8 | as B: `register` → `create-room` (plain); as A: `login`; as B: `invite <A>`; as A: `join`; as A: `send "ping from A <stamp>"`; as B: `timeline` | every call `"ok":true`; B's timeline reads `"count":1` with A's "ping from A …" body in the clear (room created without `--encrypt`) |
| S9 | as A: `create-room --encrypt`; as B: `register`; `invite`; `join`; then `sync`(B), `sync`(A), `send`(A, "secret from A …"), `timeline`(B) | every call `"ok":true`; B's timeline shows `"count":1` and the "secret from A …" body as PLAIN TEXT — a decrypted read is the whole point, an encrypted payload here means the crypto path broke |
| S10 | as A: `send` "secret from A after B restart …" while no B process runs; as B: `sync` (new process, same store); `timeline` | every call `"ok":true`; B's timeline shows `"count":2` including the message sent after B restarted — keys survived the restart without a new key exchange |

## ПРОВЕРИТЬ before trusting a green run

1. **Which binary ran.** The baseline run used a `bc_console` built on
   2026-10-03 at 07:22, which predates the current `main`. A fresh run must
   rebuild it from the tree under test, and the current `main` contains a
   change to two profile getters (they now bound their wait). No scenario here
   calls a profile getter — the runner only issues `versions`, `register`,
   `login`, `create-room`, `invite`, `join`, `send`, `sync`, `timeline`,
   `e2ee-status` — so the expected outputs above do not move, but the binary's
   sha256 does and must be stated with the run.
2. **Stand identity.** The baseline was taken against the stand instance the
   node owner reported at 23:06. If the node restarts again before the run,
   re-read what the run asserts rather than the run's own summary: users and
   rooms are created fresh per run (STAMP in the name), so a stale account from
   an earlier day cannot make a scenario pass or fail.
3. **STAMP-dependent text.** Room names, user ids and message bodies all embed
   the run's own stamp. Compare the shape and the words that are fixed
   ("hello from bc-console", "ping from A", "secret from A"), never the digits.
4. **Store directories.** The runner wipes and recreates its store directory
   under `/tmp` per run; a run that starts before the previous one finished
   reads a half-written store and fails S9/S10 for a reason that has nothing
   to do with the code.

## Not affected by the recent merges

The header, composer and translation merges since the baseline touched the
Flutter UI only. This suite drives the console binary and prints JSON; there
is no widget tree in it, so none of those merges can move an expectation here.
Re-check this statement if a scenario ever stops being a console call.