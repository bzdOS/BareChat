# prod_probe

Walks the real user path on a live homeserver with the real core
(`bc_console`), every few minutes and after each server restart:

1. `first_sync`: sign in with the token, first /sync, rooms usable
   (`login_ms`, `first_sync_ms`, `rooms_usable_ms`, `rooms`).
2. `open_rooms`: K rooms, each with members and the last N history events
   (`timeline_ms` per room, `ms` per room is checked against `room_open_ms`).
3. `roundtrip`: send in the probe room from one session, receive it through a
   second session of the same account via /sync.
4. `revoke` (optional, OFF by default, `PROBE_REVOKE=1`): logs the token out
   and expects M_UNKNOWN_TOKEN with soft_logout=false plus the core reporting
   the session ended. It destroys the token, so never enable it on a token you
   do not own or cannot reissue.

## Account

The account must be a dedicated probe account that is a member of the same
rooms as the real user (same room count and history size). It is created by the
server's administrator, never by this tool. The probe has no password; the
server issues an access token, kept in a file readable only by the probe user.

## Environment

| variable | meaning |
|---|---|
| `BARECHAT_HS` | homeserver base URL |
| `BC_TOKEN_FILE` | path to a file whose first line is the access token (read by `bc_console`; never put in argv or printed) |
| `PROBE_ROOM_ID` | room the probe sends its message in |
| `PROBE_HUB_PROJECT`, `PROBE_HUB_ASSIGNEE`, `PROBE_HUB_BY` | passed to `hub task add` / `hub task update` |
| `PROBE_CONSOLE` | path to the `bc_console` binary (default: `bc_console` on PATH) |
| `PROBE_THRESHOLDS` | thresholds JSON (default: `thresholds.json` here) |
| `PROBE_OPEN_ROOMS` / `PROBE_HISTORY_EVENTS` | K rooms (5) and N events (30) |
| `PROBE_OUT_DIR` | where `probe.jsonl` and `state.json` go (default: `out/` here) |
| `PROBE_REVOKE` | `1` to run the revoke step |

`bc_console` itself also accepts `-` (stdin) or `@FILE` in the password slot,
and `BC_TOKEN_FILE` in place of `<user> <pass>` for every verb.

## Output

One JSON object per run appended to `probe.jsonl`:
`{"ts","ok","steps":[{"step","ok","ms","detail"}],"failures":[{"step","reason"}]}`.
Exit code 0 when everything passed and stayed under thresholds, 1 otherwise,
2 for missing env.

On a failed step or a threshold breach a hub task is added. `state.json` keeps
the task id per step; a repeat of the same step within an hour updates that
task instead of opening another.

## Tests

`python3 test_probe.py` (uses a fake console in a temp dir; no network).
