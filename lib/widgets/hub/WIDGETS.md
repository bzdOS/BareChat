# Hub widget contract (0.7 L2 / widget-vocab-09)

- Library: `ui.widgets` (rfw `LocalWidgetLibrary` name)
- `widget_set_version` (semver, authoritative): `1.1.0`
- `widget_set_version_num` (derived, = major*10000 + minor*100 + patch): `10100`
  - single source is the semver field; client compares semver only (ADR §3.1).
- Source of truth: this file + `lib/widgets/hub/hub_widget_library.dart`.
- Design tokens: `schema/design_tokens.xml` / `lib/barechat/generated/design_tokens.g.dart` (host theme; never hardcode palette).

## Rules
- Pure render widgets: arguments in, `onEvent`/callbacks out. No hub data/logic inside.
- Missing value = field absent (no `null` in data docs / rfw DynamicContent contract).
- SyncChip is native (used in chat list by host) but registered under its stable name.

## Widgets (step 1)

| Widget name | Kind | Args (data) | Event(s) | Notes |
|---|---|---|---|---|
| `TaskCard` / `kanbanCard` | pure | `id:String`, `title:String`, `priority:high\|med\|low`, `status:open\|in_progress\|blocked\|done\|closed?`, `updated:int?` (unix seconds), `assignee:String?`, `dep:String?`, `live:bool` | `onOpen` `{id}` | kanban card; no drag |
| `StatusChip` / `attemptChip` | pure | `kind:String` (dead/lead/...), `title:String`, `body:String?`, `time:String?` | `onOpen` `{}` | attempt/status chip |
| `JournalRow` | pure | `kind:String` (решение/факт/урок/сделано), `text:String`, `time:String?`, `tone:String?` | `onTap` `{}` | journal line |
| `PresenceStrip` | pure | `people:List<{name,state,kind,hue?,note?}>` | `onSelect` `{name}` | presence row |
| `PresencePill` | pure | `name:String`, `state:working\|waiting\|gone`, `kind:agent\|role` | `onTap` `{name}` | one presence pill |
| `SyncChip` | pure/native | `mode:direct\|relay\|offline`, `text:String?` | `onTap` `{}` | native in chat list; registered name |
| `LawsCard` | pure | `laws:List<String>` | `onOpen` `{}` | project laws |
| `MetricSpark` | pure | `values:List<num>`, `label:String?`, `tone:String?` | — | sparkline metric |
| `TaskStepper` | pure | `steps:List<String>`, `currentIndex:int` | — | task state stepper |
| `HubColumn` | container | `children:List<Widget>`, `gap:num?` | — | column container |
| `HubRow` | container | `children:List<Widget>`, `gap:num?` | — | row container |
| `HubGrid` | container | `children:List<Widget>`, `columns:int`, `gap:num?` | — | grid container |
| `HubList` | container | `children:List<Widget>`, `gap:num?` | — | list container |
| `KanbanColumn` | container | `title:String`, `count:int`, `tasks:List`, `onOpenTask` `{id}` | `onOpenTask` `{id}` | kanban column; no drag |
| `GraphView` | wrapper+data | `nodes[] {id,label,state}`, `edges[] {from,to,kind}`, `criticalPath[]`, `trajectory{}`, `onSelectNode`, `onFocusCriticalPath` | `onSelectNode`, `onFocusCriticalPath` | local canvas; drawing on host, no rfw gestures/custom painter |
| `TempoLine` | data | `closed:int`, `total:int`, `per_day:String`, `span:int`, `days[]` | — | pace of closing |
| `MachinesPlate` | data | `n:int`, `at:int` | — | machines that write the hub; no plate before an exchange |
| `ResourceMap` | data | `all:int`, `center:String?`, `items[] {slug,type,degree}`, `edges[] {from,rel,to}` | — | the most linked resource card and its neighbours; names, kinds and links only |
| `MorningReport` | wrapper+data | `closed_today:int`, `blocked:int`, `critical_path:int`, `rows[] {agent,text}` | — | button, report in a window |
| `WhatsNew` | wrapper+data | `rows[] {agent,text}` | — | button, newest journal lines in a window |

## Not in this step (next order)
Thread/AttemptList, Gates/Market placeholders.

## The view package

The hub view is data; the app only draws it with the library above. The hub
plugin inside the core answers it for one project room
(`barechat_hub_view`): `{"widgets": [{"type": "<name>", "data": {...}}], "data": {...}}`.

- `data` of a widget is its arguments from the table; a container takes its nested
  widgets as `data.children`, a list of the same `{type, data}` objects.
- A top-level `Text` takes a string as `data`; `Column` and `Row` are drawn as
  `HubColumn` and `HubRow`.
- List shapes, one package entry per role: `TaskCard` with
  `columns: {open: [...], closed: [...]}` draws one card per item (a task id, or an
  object with the card arguments above); `JournalRow` with `entries: [...]` draws
  one row per entry (`kind`, `text`, `time` or unix seconds `ts`). A presence
  record may carry `agent` for `name` and `status` for `note`.
- A column's head shows its count: the cards that came, or the room's open
  count (open column) and `tasks` minus it (closed column) when larger. The
  closed column is folded to its head; `collapsed: false` in the entry's data
  shows it.
- `HubFallback` entries, unknown types and `null` values are left out.
