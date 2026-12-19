# Gate coverage of the screen-scenario steps, 0.6

What this is: the step names the three screen harnesses really run
(`tool/linux`, `tool/windows`, `tool/android_scenario`, read-only: their scenarios
are frozen), set against what the headless gate runs. The comparison goes one
way only: the missing steps are added to `schema/barechat.xml` (and generated),
the frozen harnesses are not touched.

The gate means `scripts/headless_gate.sh`:

- `--core console` (the acceptance run): raises its own matrix-hs, registers two
  users, runs the gate's own room/invite/join/send/sync smoke flow, then **every**
  `tool/scenario/generated/*.console.g.tsv` through `bc_console`, then the core
  unit tests. No frame, no OCR: every step is a client-core call or a read of the
  server's own state.
- the headless suite (`*.headless.g.tsv`, run by `tool/scenario/headless_runner.py`):
  the widget scenarios against the model driver in the app test. It is listed
  here for the areas, but it is not part of the `--core console` acceptance.

Legend: `gate` = a console scenario covers the same client-core path now;
`headless only` = covered by the headless suite, not by the console gate;
`screen only` = the step's meaning is a frame, a layout or a device action, so it
does not honestly transfer to a headless gate; `missing` = nothing covers it.

## 1. Matrix chats

| screen step (linux / windows / android) | gate `--core console` | headless suite |
| --- | --- | --- |
| login / `login_a` / `login` | gate (every console scenario signs in through the core) | `login` |
| chat_list (windows: room created and its row shown) | gate, by data: `open-room` taps the room row (join-state, ignore-user-visibility) | `open-room` |
| chat_open / `open_encrypted_chat` | gate: `open-room` | `open-room` |
| send_ab / `a_to_b` / `encrypted_phone_to_peer` | missing (A sends: console driver can, no scenario does) | `send-message` |
| recv_ba / `b_to_a` / `encrypted_peer_to_phone` | gate, one direction: B sends in ignore-user-visibility | `receive-message` |
| settings, room menu | screen only | - |
| new_room_* (android) | missing | - |

## 2. Two-side encryption

| screen step | gate | headless |
| --- | --- | --- |
| `room_state` / encrypt / join-state: A's room rows vs the server's m.room.encryption | gate: `join-state` (A side, `join_state_core.py`) | - |
| b_join / `join_a` / accept_invite: B invites, A accepts, A joins | gate: `invite-join` (added here; `invite_join_core.py` checks joined members and A's rows) | - |
| B's side of the encrypted room (B joins, B sees the encryption) | missing: the console twin checks membership, not B's encryption flag | - |
| e2ee_preview_after_restart, preview_after_restart | screen only (the preview text) | - |
| reaction_wire_encrypted_only (android) | missing | - |
| encrypted send/receive both sides | missing | - |

## 3. Media (26 shared steps: 11 recv, 11 send, autosave, offline send, cancel upload, saved sha)

| screen step | gate | headless |
| --- | --- | --- |
| media_recv_file, _image, _sticker, _video, _voice | missing | `receive-file`, `receive-image`, `receive-sticker`, `receive-video`, `receive-voice` |
| media_send_file, _image, _sticker, _video_note | missing | `send-file`, `send-image`, `send-sticker-from-jpeg-photo`, `send-sticker-own-photo`, `send-video-note` |
| media_recv_archive, _nonlatin, _image_exif, _images_multi, _video_note, _file_large | missing | - |
| media_send_archive, _nonlatin, _image_exif, _images_multi, _video, _voice, _file_large | missing | - |
| media_autosave_gallery | screen only (the device gallery) | - |
| media_offline_send, media_cancel_upload | missing (needs the offline/cancel path in the console driver) | - |
| media_saved_file_sha | missing | - |

Count: 9 of the 26 shared media steps are in the headless suite, 0 in the
console gate.

## 4. Offline queue

| screen step (linux / windows / android) | gate | headless |
| --- | --- | --- |
| net_down / net_cut | missing: the console driver has no network-cut action | - |
| net_up / net_restore | missing | - |
| send_after / send_after_restore / net_phone_message_after_restore | missing | - |
| recv_after / recv_after_restore / net_peer_message_after_restore | missing | - |
| b_send_offline / net_offline_peer_message | missing | - |
| media_offline_send | missing | - |

## 5. Reactions, edit, delete

| screen step | gate | headless |
| --- | --- | --- |
| edit / next_after_edit (the edited event is a new event) | missing (console driver supports the actions, no scenario) | `edit-own` |
| reply | missing | - |
| e2ee_reaction / reaction_input_phone | gate: `reaction-console` (react on a peer message, chip key and count) | `reaction` |
| e2ee_reaction_withdraw | gate: `reaction-console` (un-react redacts the chip away) | `reaction` (un-react) |
| delete_message_both_sides | missing | `delete-own` |
| reaction_redacted_no_trace(_after_restart), reaction_no_empty_own_bubble, reaction_visible_both_sides | missing | - |

## 6. Restart

| screen step | gate | headless |
| --- | --- | --- |
| restart / `restart_a` / relaunch_session_kept | missing: in the console driver `relaunch-app` is a no-op (a fresh process per verb, restart on the same store not done yet) | `restart` |
| restart_chat / restart_history | missing | - |
| unread_before_restart, e2ee_preview_after_restart, preview_after_restart | screen only | - |
| cold_start_1..3 (android) | screen only | - |

## 7. Agents (14 shared steps)

| screen step | gate | headless |
| --- | --- | --- |
| agent_pick_model, agent_reply, agent_switch_mid_chat, agent_chat_restart | missing | `agent-model-switch`, `agent-conversation-kept` |
| agent_setup, agent_restart, agent_model_missing, agent_bad_key, agent_no_network, agent_two_chats, agent_effort_restart, agent_search, agent_return | missing | `agent-without-login` (setup) |
| agent_free_{provider} | missing | - |

## Red runs of the last three days (autobuild journal, first-failing steps)

| red step | gate catches it? |
| --- | --- |
| login | yes: every console scenario signs in |
| chat_list (windows) | partly: `open-room` needs the room row; the run itself was a test defect (the row was searched by text), not an app one |
| encrypt (windows), open_encrypted_chat (android) | partly: `join-state` checks A's row flag; opening an encrypted room as such no |
| join_a (linux), accept_invite (android) | no before this change; `invite-join` covers the invite/accept/join membership now |
| send_ab (windows) | no (headless `send-message` only) |
| e2ee_reaction (windows) | yes now: `reaction-console` (react + withdraw on a peer message) |
| media_send_sticker, media_send_file, media_send_video, media_send_video_note, media_recv_video_note, media_cancel_upload, media_autosave_gallery | no (media is not in the console gate) |
| unread_before_restart (windows) | no (restart is not in the console gate) |
| android media_send_* (18.12) | not counted: the cause was the environment (adbd as root on the device), not the code |
| lint-ui-logic | not a gate step (the UI logic lint) |
| schema-scenarios | that is the headless suite itself, not a gate step |
| hubfixture | not a gate step (the hub scenarios) |

## Delta in this change

- `invite-join` (console): the invite/accept/join membership through the client
  core, the console twin of the frozen harnesses' `join_a` / `b_join` /
  `accept_invite`. It closes the two red steps of 18.12/19.12 (`join_a`,
  `accept_invite`) and needs no frame.
- `invite-join-membership` added to `schema/barechat.xsd` (the step action list)
  and the step table generated from the schema.
- `reaction-console` (console): react on a peer message, the chip shows the key
  and its count after a sync, un-react redacts it away. It is the console twin
  of the headless `reaction` and closes the `e2ee_reaction` red of 19.12
  (windows) without a frame.

Still open (next slices): a console twin for the A->B send/receive, for
edit/delete, then media; the offline queue and restart need new console driver
actions first (network cut, restart on the same store).
