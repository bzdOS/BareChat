// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_HUB_CATALOG_CORE
/// purpose: The client's view of one hubd catalog, read from the catalog's own files and never
///   from a second client: the space name is the fleet space name the design fixes,
///   every project room comes from the projects registry (`projects/<slug>.md`), every agent
///   contact from the roles registry (the queue files `queues/<role>.<node>.queue.md`), every task
///   card and status from the stored tasks (`tasks.json`), every thread line and board decision
///   from the journal (`journal.<node>.jsonl`), every agent step from the queue blocks, and the
///   sync field from the hub's own sync marker (`.sync-status`, absent on a standalone offline
///   hub). This is the one implementation of the view (no second one on Dart or Python), so an
///   offline run can observe what the client shows without a homeserver, a token or a login.
/// input: `dir` - the hub catalog folder (BC_HUB_DIR); its `projects/`, `queues/`, `tasks.json`,
///   `journal*.jsonl` and `.sync-status`.
/// output: `HubCatalog` and `rows()` - the semantics rows `(fleet-hub.<widget>, value)` whose ids
///   come from the schema-generated `semantics_ids_g`. A missing file is an empty part of the
///   catalog, not an error; a path that is not a directory is.
/// sideEffects: none - read-only directory and file reads, no hub writes, no network.
use std::collections::BTreeSet;
use std::path::Path;

use crate::semantics_ids_g::fleet_hub;

/// The fleet space name the client shows for the hub. Display dressing only: the
/// hub's room policy lives in the server runtime, not in this client.
pub const FLEET_SPACE_NAME: &str = "Флот";

/// One stored task, as the client's task card shows it.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct TaskRow {
    pub id: String,
    pub text: String,
    pub importance: String,
}

/// One journal line (thread line or board decision).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JournalRow {
    pub kind: String,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct HubCatalog {
    /// The fleet space name the client shows for the hub.
    pub space: String,
    /// The sync field: "synced" when the hub carries a sync marker, else "offline".
    pub sync: String,
    /// Project room slugs, one per project card in the catalog's projects registry.
    pub project_rooms: Vec<String>,
    /// Agent contacts, one per role in the catalog's queues registry.
    pub agent_contacts: Vec<String>,
    /// Task cards, `"<id> <text>"` per stored task.
    pub task_cards: Vec<String>,
    /// Task statuses, `"<id> <importance>"` per stored task.
    pub task_statuses: Vec<String>,
    /// Thread lines, `"<task id> <journal text>"` per journal line naming a task.
    pub threads: Vec<String>,
    /// Board lines: the journal's decision texts.
    pub board: Vec<String>,
    /// Agent steps: the queue block texts.
    pub agent_steps: Vec<String>,
}

impl HubCatalog {
    /// The semantics rows of the view. `rows()` is a flat list; the artefact writer sorts it.
    pub fn rows(&self) -> Vec<(String, String)> {
        let mut rows = vec![
            (fleet_hub::SPACE.to_string(), self.space.clone()),
            (fleet_hub::SYNC.to_string(), self.sync.clone()),
        ];
        let mut push = |id: &str, values: &[String]| {
            rows.extend(values.iter().map(|v| (id.to_string(), v.clone())));
        };
        push(fleet_hub::PROJECT_ROOM, &self.project_rooms);
        push(fleet_hub::AGENT_CONTACT, &self.agent_contacts);
        push(fleet_hub::TASK_CARD, &self.task_cards);
        push(fleet_hub::TASK_STATUS, &self.task_statuses);
        push(fleet_hub::TASK_THREAD, &self.threads);
        push(fleet_hub::HUB_BOARD, &self.board);
        push(fleet_hub::AGENT_STEP, &self.agent_steps);
        rows
    }
}

// START_HUB_CATALOG_SOURCE
// contract:
//   input: rel - a path relative to the catalog root ("", "projects", "journal.a.jsonl").
//   output: list - the file names directly inside that folder; read - one file's text.
//     A missing folder or file is empty, never an error (the catalog's own rule).
// sideEffects: none; DirSource reads the folder.
pub trait CatalogSource {
    fn list(&self, rel: &str) -> Vec<String>;
    fn read(&self, rel: &str) -> Option<String>;
}

/// The catalog on disk: the offline hub directory (BC_HUB_DIR).
pub struct DirSource<'a>(pub &'a Path);

impl CatalogSource for DirSource<'_> {
    fn list(&self, rel: &str) -> Vec<String> {
        let dir = if rel.is_empty() { self.0.to_path_buf() } else { self.0.join(rel) };
        let Ok(entries) = std::fs::read_dir(&dir) else {
            return Vec::new();
        };
        let mut names: Vec<String> = entries
            .flatten()
            .filter(|e| e.file_type().map(|t| t.is_file()).unwrap_or(false))
            .map(|e| e.file_name().to_string_lossy().to_string())
            .collect();
        names.sort();
        names
    }

    fn read(&self, rel: &str) -> Option<String> {
        std::fs::read_to_string(self.0.join(rel)).ok()
    }
}
// END_HUB_CATALOG_SOURCE

// START_HUB_CATALOG_REGISTRY
// contract:
//   input: src - the catalog source; rel - one registry folder; key_of - how a file name
//     becomes a registry key (None skips it).
//   output: the sorted, de-duplicated keys of the files directly inside rel; a missing
//     folder is an empty registry (the hub has none of that kind yet), never an error.
// sideEffects: reads the source only.
fn registry_keys(src: &dyn CatalogSource, rel: &str, key_of: impl Fn(&str) -> Option<String>) -> Vec<String> {
    let mut keys = BTreeSet::new();
    for name in src.list(rel) {
        if let Some(key) = key_of(&name) {
            keys.insert(key);
        }
    }
    keys.into_iter().collect()
}
// END_HUB_CATALOG_REGISTRY

// START_HUB_CATALOG_STORE
// contract:
//   input: dir - the hub catalog folder.
//   output: the stored parts of the catalog: tasks (tasks.json), journal rows
//     (journal.<node>.jsonl, the local-only life journal skipped), queue block texts
//     (queues/*.queue.md) and the sync field (.sync-status). Every part is independent
//     and a missing or unreadable file is an empty part, not an error.
// sideEffects: reads those files only.
fn json_lines(text: String) -> Vec<serde_json::Value> {
    text.lines()
        .filter_map(|line| serde_json::from_str::<serde_json::Value>(line).ok())
        .collect()
}

fn journal_files(src: &dyn CatalogSource) -> Vec<String> {
    let mut files: Vec<String> = src
        .list("")
        .into_iter()
        .filter(|name| name.starts_with("journal") && name.ends_with(".jsonl") && name != "journal.life.jsonl")
        .collect();
    files.sort();
    files
}

/// One task as tasks.json or a task event stores it.
fn task_row(t: &serde_json::Value) -> Option<TaskRow> {
    let id = t.get("id").and_then(|v| v.as_str()).unwrap_or("").to_string();
    if id.is_empty() {
        return None;
    }
    Some(TaskRow {
        id,
        text: t.get("text").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        importance: t.get("importance").and_then(|v| v.as_str()).unwrap_or("").to_string(),
    })
}

// START_HUB_CATALOG_TASKS
// contract:
//   input: src - the catalog source.
//   output: the task cards and statuses, one row per task id: tasks.json first,
//     then, for ids tasks.json does not hold, the task event mirrors of every node
//     (tasks.<node>.events.jsonl) folded in time order: an event's `t` is the whole
//     task, a "set" event's `patch` changes only the fields it names. The core's own
//     hub writes only the mirrors; a hubd hub also has tasks.json.
// sideEffects: reads the source only.
fn stored_tasks(src: &dyn CatalogSource) -> Vec<TaskRow> {
    let mut from_store = BTreeSet::new();
    let mut by_id = std::collections::BTreeMap::new();
    let value = src
        .read("tasks.json")
        .and_then(|text| serde_json::from_str::<serde_json::Value>(&text).ok())
        .unwrap_or(serde_json::Value::Null);
    for t in value.get("tasks").and_then(|t| t.as_array()).cloned().unwrap_or_default() {
        if let Some(row) = task_row(&t) {
            from_store.insert(row.id.clone());
            by_id.insert(row.id.clone(), row);
        }
    }
    let mut events = Vec::new();
    let mut names = src.list("");
    names.sort();
    for name in names {
        if name.starts_with("tasks.") && name.ends_with(".events.jsonl") {
            events.extend(json_lines(src.read(&name).unwrap_or_default()));
        }
    }
    // Stable: events of one file keep their order when the stamps are equal.
    events.sort_by_key(|e| e.get("ts").map(|ts| ts.as_str().map_or_else(|| ts.to_string(), str::to_string)));
    for event in events {
        if let Some(row) = event.get("t").and_then(task_row) {
            if !from_store.contains(&row.id) {
                by_id.insert(row.id.clone(), row);
            }
            continue;
        }
        let (Some(id), Some(patch)) = (event.get("id").and_then(|v| v.as_str()), event.get("patch")) else {
            continue;
        };
        if from_store.contains(id) {
            continue;
        }
        if let Some(row) = by_id.get_mut(id) {
            if let Some(text) = patch.get("text").and_then(|v| v.as_str()) {
                row.text = text.to_string();
            }
            if let Some(importance) = patch.get("importance").and_then(|v| v.as_str()) {
                row.importance = importance.to_string();
            }
        }
    }
    by_id.into_values().collect()
}
// END_HUB_CATALOG_TASKS

fn stored_journal(src: &dyn CatalogSource) -> Vec<JournalRow> {
    let mut rows = Vec::new();
    for file in journal_files(src) {
        for value in json_lines(src.read(&file).unwrap_or_default()) {
            let text = value.get("text").and_then(|v| v.as_str()).unwrap_or("");
            if text.is_empty() {
                continue;
            }
            rows.push(JournalRow {
                kind: value.get("kind").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                text: text.to_string(),
            });
        }
    }
    rows.sort_by(|a, b| (a.kind.as_str(), a.text.as_str()).cmp(&(b.kind.as_str(), b.text.as_str())));
    rows
}

/// A queue file `queues/<role>.<node>.queue.md`: the role is the part before the first dot.
fn queue_role(file: &str) -> Option<String> {
    let stem = file.strip_suffix(".queue.md")?;
    let role = stem.split('.').next().unwrap_or(stem);
    (!role.is_empty()).then(|| role.to_string())
}

/// The message texts of one queue file: a block starts at a `## ` header line; every non-empty
/// line after it (until the next header) is part of that block's text.
fn queue_blocks(text: &str) -> Vec<String> {
    let mut blocks = Vec::new();
    let mut current: Option<Vec<&str>> = None;
    for line in text.lines() {
        if line.starts_with("## ") {
            if let Some(body) = current.take() {
                blocks.push(body.join("\n"));
            }
            current = Some(Vec::new());
        } else if let Some(body) = current.as_mut() {
            if !line.trim().is_empty() {
                body.push(line);
            }
        }
    }
    if let Some(body) = current {
        blocks.push(body.join("\n"));
    }
    blocks.into_iter().filter(|b| !b.is_empty()).collect()
}

fn queue_texts(src: &dyn CatalogSource) -> Vec<String> {
    let mut texts = Vec::new();
    for name in src.list("queues") {
        if queue_role(&name).is_some() {
            texts.extend(queue_blocks(&src.read(&format!("queues/{name}")).unwrap_or_default()));
        }
    }
    texts.sort();
    texts.dedup();
    texts
}

fn sync_field(src: &dyn CatalogSource) -> String {
    match src.read(".sync-status") {
        Some(text) if !text.trim().is_empty() => text.trim().to_string(),
        _ => "offline".to_string(),
    }
}

/// True when `text` names the task id as `#<id>` (a token: `#n-1` matches, `#n-10` not).
fn names_task(text: &str, id: &str) -> bool {
    let needle = format!("#{}", id);
    let mut hay = text;
    while let Some(at) = hay.find(&needle) {
        let rest = &hay[at + needle.len()..];
        if !rest.starts_with(|c: char| c.is_ascii_digit()) {
            return true;
        }
        hay = rest;
    }
    false
}
// END_HUB_CATALOG_STORE

/// A project card file `projects/<slug>.md` (history snapshots live in `projects/history/`, a
/// subfolder, and are not read: they are not the current registry).
fn project_slug(file: &str) -> Option<String> {
    file.strip_suffix(".md").filter(|s| !s.is_empty()).map(str::to_string)
}

/// A role queue file `queues/<role>.<node>.queue.md`; the role is the part before the first dot,
/// so a legacy `<role>.queue.md` (no node) names the same role.
fn role_name(file: &str) -> Option<String> {
    queue_role(file)
}

/// Read the client view of the hub catalog at `dir` (the offline hub folder).
pub fn read_hub_catalog(dir: &Path) -> Result<HubCatalog, String> {
    if !dir.is_dir() {
        return Err(format!("hub catalog: not a directory: {}", dir.display()));
    }
    Ok(read_hub_catalog_source(&DirSource(dir)))
}

/// Read the client view from any catalog source.
pub fn read_hub_catalog_source(src: &dyn CatalogSource) -> HubCatalog {
    let tasks = stored_tasks(src);
    let journal = stored_journal(src);
    let threads = tasks
        .iter()
        .flat_map(|t| {
            journal
                .iter()
                .filter(|j| names_task(&j.text, &t.id))
                .map(move |j| format!("{} {}", t.id, j.text))
        })
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect();
    HubCatalog {
        space: FLEET_SPACE_NAME.to_string(),
        sync: sync_field(src),
        project_rooms: registry_keys(src, "projects", project_slug),
        agent_contacts: registry_keys(src, "queues", role_name),
        task_cards: tasks.iter().map(|t| format!("{} {}", t.id, t.text)).collect(),
        task_statuses: tasks.iter().map(|t| format!("{} {}", t.id, t.importance)).collect(),
        threads,
        board: journal
            .iter()
            .filter(|j| j.kind == "decision")
            .map(|j| j.text.clone())
            .collect::<BTreeSet<_>>()
            .into_iter()
            .collect(),
        agent_steps: queue_texts(src),
    }
}
// END_HUB_CATALOG_CORE

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn a_set_event_patches_the_stored_task() {
        let dir = TempDir::new("set-event");
        let events = concat!(
            r#"{"ev":"add","id":"n1-1","t":{"id":"n1-1","text":"one","importance":"normal"},"ts":"1"}"#,
            "\n",
            r#"{"ev":"set","id":"n1-1","patch":{"importance":"high"},"ts":"2"}"#,
            "\n"
        );
        fs::write(dir.0.join("tasks.n1.events.jsonl"), events).unwrap();
        assert_eq!(read_hub_catalog(&dir.0).unwrap().task_statuses, vec!["n1-1 high".to_string()]);
    }

    struct TempDir(std::path::PathBuf);

    impl TempDir {
        fn new(tag: &str) -> Self {
            let path = std::env::temp_dir().join(format!(
                "hub-catalog-{tag}-{}-{}",
                std::process::id(),
                std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .unwrap()
                    .as_nanos()
            ));
            fs::create_dir_all(&path).unwrap();
            TempDir(path)
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn a_missing_registry_is_empty_not_an_error() {
        let hub = TempDir::new("empty");
        let c = read_hub_catalog(&hub.0).unwrap();
        assert_eq!(c.project_rooms, Vec::<String>::new());
        assert_eq!(c.agent_contacts, Vec::<String>::new());
        assert_eq!(c.task_cards, Vec::<String>::new());
        assert_eq!(c.sync, "offline");
    }

    #[test]
    fn a_path_that_is_not_a_directory_is_an_error() {
        assert!(read_hub_catalog(Path::new("/nonexistent-hub-catalog-x")).is_err());
    }

    #[test]
    fn duplicate_names_collapse() {
        let hub = TempDir::new("dup");
        fs::create_dir_all(hub.0.join("queues")).unwrap();
        fs::write(hub.0.join("queues/role.one.queue.md"), "").unwrap();
        fs::write(hub.0.join("queues/role.two.queue.md"), "").unwrap();
        let c = read_hub_catalog(&hub.0).unwrap();
        assert_eq!(c.agent_contacts, vec!["role"]);
    }

    #[test]
    fn stored_tasks_and_journal_make_cards_status_thread_and_board() {
        let hub = TempDir::new("store");
        fs::write(
            hub.0.join("tasks.json"),
            r#"{"tasks":[{"id":"n-1","text":"first task","importance":"high"},
                         {"id":"n-10","text":"tenth task","importance":"normal"}]}"#,
        )
        .unwrap();
        fs::write(
            hub.0.join("journal.n.jsonl"),
            "{\"kind\":\"task\",\"text\":\"+ task #n-1: first task\"}\n\
             {\"kind\":\"decision\",\"text\":\"approved: go on\"}\n\
             {\"kind\":\"task\",\"text\":\"+ task #n-10: tenth task\"}\n",
        )
        .unwrap();
        let c = read_hub_catalog(&hub.0).unwrap();
        assert_eq!(c.task_cards, vec!["n-1 first task", "n-10 tenth task"]);
        assert_eq!(c.task_statuses, vec!["n-1 high", "n-10 normal"]);
        // #n-1 is a token: the n-10 line does not count as a thread line of n-1
        assert_eq!(
            c.threads,
            vec![
                "n-1 + task #n-1: first task",
                "n-10 + task #n-10: tenth task"
            ]
        );
        assert_eq!(c.board, vec!["approved: go on"]);
    }

    #[test]
    fn a_sync_marker_is_the_sync_field() {
        let hub = TempDir::new("sync");
        fs::write(hub.0.join(".sync-status"), "synced\n").unwrap();
        assert_eq!(read_hub_catalog(&hub.0).unwrap().sync, "synced");
    }

    #[test]
    fn queue_blocks_are_agent_steps() {
        let hub = TempDir::new("queue");
        fs::create_dir_all(hub.0.join("queues")).unwrap();
        fs::write(
            hub.0.join("queues/r.n.queue.md"),
            "\n## 2026-01-01 00:00 · from owner · id n-1\nhello\n\nfrom the owner\n\n## 2026-01-01 00:01 · from owner\nsecond\n",
        )
        .unwrap();
        let c = read_hub_catalog(&hub.0).unwrap();
        assert_eq!(c.agent_steps, vec!["hello\nfrom the owner", "second"]);
    }
}
