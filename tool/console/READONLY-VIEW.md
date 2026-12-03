# bc_console read-only presentation commands

Two commands that print, as JSON, what the BareChat UI shows for an account's
rooms, computed by the same core functions the app uses. Meant for external
conformance tests ("how does BareChat present these rooms") run with a
read-only account (the server answers 403 to every write). Generic Matrix only.

## Build

    cargo build -p barechat_core --bin bc_console --release

## Environment

- `BARECHAT_HS`  homeserver base URL (required, e.g. `https://matrix.example.org`).
- `BC_TOKEN_FILE`  path to a file (mode 0600) whose first line is the access
  token. With it set, no user/password arguments are given. The token is never
  printed (errors pass through `scrub`). The token's device must exist
  (`/whoami` must return `device_id`).

## Commands

    BARECHAT_HS=... BC_TOKEN_FILE=/path/token bc_console rooms
    BARECHAT_HS=... BC_TOKEN_FILE=/path/token bc_console view '!room:server' [limit=50]

Output is one JSON line on stdout; failure is `{"ok":false,"error":...}` with
exit 1.

### `rooms`

    {"ok":true,"op":"rooms","rooms":[{
      "room_id":"!a:s","name":"General","topic":"...","avatar_url":"mxc://s/abc"|null,
      "canonical_alias":"#general:s"|null,"is_space":false,
      "space_parents":["!space:s"],"space_children":["!a:s"],   // space_children only on spaces
      "joined_members":12,"unread":3,
      "preview":{"sender":"@b:s","sender_name":"Bob","body":"hi","msgtype":"m.text","ts":1700000000000}|null}]}

- `name`: `room_to_json`, the function of the app's room list (m.room.name, else
  canonical alias, else the SDK's computed name from members, else room id).
- `is_space`: room type `m.space` or the app's `im.barechat.space_room` marker.
- `space_parents`: `m.space.parent` state on the room plus spaces whose
  `m.space.child` lists it.
- `unread`: the SDK's notification/unread count if non-zero, else the app's
  fallback `count_unread_from_events` over the room's last 50 events with the
  fully-read marker as cut-off (the app feeds the same function the sync delta).
- `preview`: `preview_event_from_delta` + `preview_event_value` over the same
  events, message-like events only.

### `view <room-id> [limit]`

    {"ok":true,"op":"view","room_id":"!a:s","main":[ITEM...],"threads":{"$root":[ITEM...]}}

ITEM: `event_id, sender, sender_name (room member displayname or null), ts, type,
msgtype, is_notice, body, formatted_body, edited, in_reply_to,
mentions_user_ids, reactions:{key:count}` and, for a thread root,
`thread:{count,last_ts,last_sender_name,last_body}`. A redacted event is
`{event_id,sender,sender_name,ts,redacted:true}`.

Folding rules (`client_view_from_events` in lib.rs): thread replies are only in
`threads[root]`; `m.replace` edits are never listed and the latest one (by
origin_server_ts, same sender as the target) supplies body/formatted_body, no
"* " prefix; `m.annotation` reactions are counted; only m.room.message,
m.sticker and m.room.encrypted events are items; oldest first.

## Read-only guarantee

- no `send_queue().set_enabled`, no `respawn_tasks_for_rooms_with_unsent_requests`;
- no `refill_own_one_time_keys`;
- no receipts, read markers or typing notices; no join;
- one `sync_once`, then GET /messages (and GET /state per room for `rooms`).

Known caveat: `sync_once` on an encrypted client lets matrix-sdk process its own
crypto requests (e.g. `/keys/upload` for a device that has none yet). That is
SDK behaviour, not something these commands request; a server that 403s it only
costs the E2EE state, not the output.

## Contract

The field names above are the contract for external conformance tests; changing
or removing one is a breaking change.
