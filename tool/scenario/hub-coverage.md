# Hub scenario coverage: the K configurations and the hub use cases

What this is: the hub scenarios generated from `schema/barechat.xml`
(`tool/scenario/generated/*.hub.g.tsv`) set against the four device
configurations (K1-K4) and the hub use cases (C1-C5) of the hub design.
Measured 2026-12-20 on branch `task/hub-kcoverage`, trunk `7eec2e5fef7a`.
K2's read set re-measured 2026-12-20 on branch `task/k2-role-reply-read`, trunk
`d31ce8415`, against the server form: `role_reply_read` green
(`fleet-hub.agent-step` in `tree-k2.txt`), the three client-write scenarios
still N/A.

## The scenario set

`bash tool/scenario/hub_fixtures/common.sh --list` prints exactly
`tool/scenario/generated/*.hub.g.tsv` (12 tables). Every K fixture runs this same
set: K1, K3 and K4 through `hub_fixture_main`, K2 through `hub_fixture_run`
after its own server body. The set is never a hand list, so a scenario added to
the schema enters every configuration on its own
(`test_list_is_the_generated_hub_set`).

## The K matrix

| config | topology | sync face | scenarios run | N/A |
| --- | --- | --- | --- | --- |
| K1 | local hub and the same hub through the server | synced | all 12 | - |
| K2 | hub only as rooms on the server, no local catalog | synced | 9 | `task_card_status`, `reaction_decision`, `role_reply` |
| K3 | local hub, no server | offline | all 12 | - |
| K4 | local hub, server joins mid-run | offline -> synced | all 12 | - |

The sync face is the design matrix's (`verify_kconfig.SYNC_BY_CONFIG`), checked
against each fixture's own declaration for all four (`test_the_k_matrix_is_the_fixtures_own_declaration`).
The N/A set on K2 is exactly the scenarios that write through the client's hub
path (`test_k2_na_lines_are_exactly_the_client_write_scenarios`): with no local
catalog a client write would go to whatever hub the CLI falls back to. The
runner prints one N/A line with the reason instead of running them, so an
inapplicable scenario is never counted as green.

### The scenario x K grid

Every generated hub scenario against every configuration, one cell each: `run`
or the documented `N/A` with its reason, never silence. It is generated from
the set and `verify_kconfig.N_A_BY_CONFIG` by `python3 tool/scenario/hub_matrix.py`,
and the block below is checked against that output, so the table cannot drift
from the code it describes:

<!-- hub-matrix:start -->
| scenario | K1 | K2 | K3 | K4 |
| --- | --- | --- | --- | --- |
| `agent_task_visible` | run | run | run | run |
| `connect_midrun` | run | run | run | run |
| `hub_catalog_view` | run | run | run | run |
| `hub_silent_setup` | run | run | run | run |
| `reaction_decision` | run | N/A: write scenario is N/A on K2 | run | run |
| `reaction_decision_read` | run | run | run | run |
| `role_reply` | run | N/A: write scenario is N/A on K2 | run | run |
| `role_reply_read` | run | run | run | run |
| `sync_status` | run | run | run | run |
| `task_card_read` | run | run | run | run |
| `task_card_status` | run | N/A: write scenario is N/A on K2 | run | run |
| `thread_details` | run | run | run | run |
<!-- hub-matrix:end -->

12 scenarios x 4 configurations = 48 cells: 45 run, 3 N/A on K2 (the three
client-write scenarios). Every use case that has a hub view is run on every
configuration; the only cells a configuration does not run are the ones whose
write goes through a local hub it does not have, and each of those has its read
twin running on all four.

## Scenarios against the use cases

| scenario | use case | what it checks |
| --- | --- | --- |
| `hub_catalog_view` | C1 read | fleet space, project room, agent contact, no duplicate room |
| `task_card_read` | C1 read | card opens, its status shown; runs on every K |
| `task_card_status` | C1 write | card opens, status edited, new status shown |
| `thread_details` | C1 read | card, thread, thread line |
| `reaction_decision` | C1/C2 decision write | reaction on the card, board shows `approved` |
| `reaction_decision_read` | C1/C2 decision read | the card opens, the board line the seed wrote is shown; runs on every K |
| `role_reply_read` | C2 read | role picked from the agent contact, the seeded queue line shown; runs on every K |
| `role_reply` | C2 write/queue | owner message enters the role queue; no room-to-hub write (bridge READONLY) |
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

C3, the own agent: the hub half is covered (the agent is a contact in the hub
view), the missing half is the key on the device - a headless scenario that
opens agent-settings from app-settings, saves a key for the active provider and
expects the masked key, then removes it and expects the field empty. The
agent-settings screen is in the schema and no generated scenario addresses it
yet; it is not a hub-screen scenario, so it is its own slice, not another row
of the hub set.

Already in this branch: every hub widget is addressed by a generated scenario,
the console binary is found where the build puts it, the K verdict explains the
documented N/A rows, the K matrix declaration is read from all four fixtures,
the C2 read scenario runs on all four K (the write half stays N/A on K2),
the C1 card read runs on all four K (the status edit stays N/A on K2), and the
decision read runs on all four K (the reaction stays N/A on K2).
