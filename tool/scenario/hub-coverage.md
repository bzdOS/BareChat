# Hub scenario coverage: the K configurations and the hub use cases

What this is: the hub scenarios generated from `schema/barechat.xml`
(`tool/scenario/generated/*.hub.g.tsv`) set against the four device
configurations (K1-K4) and the hub use cases (C1-C5) of the hub design.
Measured 2026-12-20 on branch `task/hub-widget-coverage`.

## The scenario set

`bash tool/scenario/hub_fixtures/common.sh --list` prints exactly
`tool/scenario/generated/*.hub.g.tsv` (9 tables). Every K fixture runs this same
set: K1, K3 and K4 through `hub_fixture_main`, K2 through `hub_fixture_run`
after its own server body. The set is never a hand list, so a scenario added to
the schema enters every configuration on its own
(`test_list_is_the_generated_hub_set`).

## The K matrix

| config | topology | sync face | scenarios run | N/A |
| --- | --- | --- | --- | --- |
| K1 | local hub and the same hub through the server | synced | all 9 | - |
| K2 | hub only as rooms on the server, no local catalog | synced | 6 | `task_card_status`, `reaction_decision`, `role_reply` |
| K3 | local hub, no server | offline | all 9 | - |
| K4 | local hub, server joins mid-run | offline -> synced | all 9 | - |

The sync face is the design matrix's (`verify_kconfig.SYNC_BY_CONFIG`), checked
against each fixture's own declaration for all four (`test_the_k_matrix_is_the_fixtures_own_declaration`).
The N/A set on K2 is exactly the scenarios that write through the client's hub
path (`test_k2_na_lines_are_exactly_the_client_write_scenarios`): with no local
catalog a client write would go to whatever hub the CLI falls back to. The
runner prints one N/A line with the reason instead of running them, so an
inapplicable scenario is never counted as green.

## Scenarios against the use cases

| scenario | use case | what it checks |
| --- | --- | --- |
| `hub_catalog_view` | C1 read | fleet space, project room, agent contact, no duplicate room |
| `task_card_status` | C1 write | card opens, status edited, new status shown |
| `thread_details` | C1 read | card, thread, thread line |
| `reaction_decision` | C1/C2 decision | reaction on the card, board shows `approved` |
| `role_reply` | C2 read/queue | role picked, owner message enters the role queue; no room-to-hub write (bridge READONLY) |
| `agent_task_visible` | C4 + C1 | the agent's hub tools create a task, sync, card visible |
| `hub_silent_setup` | C5 | space and room present, no create screen |
| `sync_status` | C1 + K face | sync field present and honest (`offline`/`synced`) |
| `connect_midrun` | C1 + K4 | offline card/status/thread, connect, space, no duplicate room |

## Not covered

- C2 write (a role answer written from the rooms into the hub): waits for the
  owner's word lifting READONLY on the bridge and the replication acceptance.
- C3 (own agent: the key on the device): the hub view shows the agent as a
  contact; the key itself is not part of the hub.
- The three K2 write scenarios above: N/A by the matrix, not skipped silently.

## Next slice (proposed)

C2 read on K2: split `role_reply` so its read steps (agent contact, the seeded
queue line) form a scenario that runs on every K, while the owner message stays
in the write scenario that K2 lists as N/A. Then the K2 column has a C2 row
instead of only an N/A line.

Already in this branch: every hub widget is addressed by a generated scenario,
the console binary is found where the build puts it, the K verdict explains the
documented N/A rows, and the K matrix declaration is read from all four
fixtures.
