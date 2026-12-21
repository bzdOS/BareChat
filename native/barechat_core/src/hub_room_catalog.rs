// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_HUB_ROOM_CATALOG
/// purpose: The hub catalog as a SERVER carries it: the files the bridge replicated
///   into rooms, folded back from the room timelines into the same path -> text map the
///   offline catalog reader takes. One carrier contract (the bridge's own content
///   keys), no second catalog schema: the rows are still `hub_catalog::HubCatalog::rows`.
///   A hub file event carries the vendor bag `net.hubd.hub` with `path` and `kind`:
///   `append` extends the file, `full` replaces it, `section` guarantees it exists (a card
///   edit; the catalog reads a project card's name, not its text). A queue room carries
///   `net.hubd.queue` on its create event (`role`) and on every block message
///   (`origin`, `ts`, `from`) with the block text as the body.
/// input: the timeline events of one room, as raw JSON values.
/// output: `BTreeMap<path, text>` of the catalog files that room holds.
/// sideEffects: none - pure folding, the network read is the caller's.
use std::collections::BTreeMap;

use serde_json::Value;

/// Content key of a hub file event (the bridge's vendor bag, same as a task card's).
pub const HUB_CONTENT_KEY: &str = "net.hubd.hub";
/// Content key of the raw carrier holding path/line for typed task/journal events.
pub const HUB_RAW_KEY: &str = "net.hubd.raw";

/// Content key of a queue block event.
pub const QUEUE_CONTENT_KEY: &str = "net.hubd.queue";

// START_HUB_ROOM_FILES
// contract:
//   input: events - one room's timeline, oldest first.
//   output: the hub files it carries, `path` -> text, in path order. Events without a
//     path (a project room's task-root card) or with a kind this reader does not know
//     are skipped, not guessed.
// sideEffects: none.
pub fn fold_hub_files(events: &[Value]) -> BTreeMap<String, String> {
    let mut files: BTreeMap<String, String> = BTreeMap::new();
    for event in events {
        let Some(content) = event.get("content") else { continue };

        // A Matrix edit (m.replace) carries the replacement body and, when the
        // publisher re-stamps the vendor bag/raw carrier, under m.new_content;
        // the m.relates_to relation stays on the top-level content. The task
        // root PDU keeps the bag on content while an edited client/publisher
        // puts it inside new_content, so read both (new_content first).
        let new_content = content.get("m.new_content").filter(|v| v.is_object());
        let relates_replace = content
            .get("m.relates_to")
            .and_then(|r| r.get("rel_type"))
            .and_then(Value::as_str)
            == Some("m.replace");
        let is_replace = relates_replace || new_content.is_some();
        let body_src = new_content.unwrap_or(content);

        let meta = body_src
            .get(HUB_CONTENT_KEY)
            .or_else(|| content.get(HUB_CONTENT_KEY));
        let Some(meta) = meta else { continue };
        let raw = body_src
            .get(HUB_RAW_KEY)
            .or_else(|| content.get(HUB_RAW_KEY));

        // Path: net.hubd.raw.path (new typed carrier), else the legacy meta.path.
        let path = raw
            .and_then(|r| r.get("path").and_then(Value::as_str))
            .filter(|p| !p.is_empty())
            .or_else(|| meta.get("path").and_then(Value::as_str))
            .filter(|p| !p.is_empty());

        let kind = meta.get("kind").and_then(Value::as_str).unwrap_or("");

        // A task-root edit is an m.replace of the root card (bag kind task-root,
        // version N+1, root names the edited event). It has no append file path
        // of its own: apply its set/patch to the tasks event mirror instead of
        // pushing a bare patch line the catalog reader cannot turn into a task.
        if is_replace && kind == "task-root" {
            let task_id = meta.get("task").and_then(Value::as_str).unwrap_or("");
            let edit_line = raw
                .and_then(|r| r.get("line").and_then(Value::as_str))
                .or_else(|| body_src.get("body").and_then(Value::as_str))
                .unwrap_or("");
            apply_task_root_edit(&mut files, path, task_id, edit_line);
            continue;
        }

        let Some(path) = path else { continue };

        // Text: raw.line + '\n' in the typed carrier, otherwise the rendered body.
        let text = raw
            .and_then(|r| r.get("line").and_then(Value::as_str))
            .map(|line| format!("{}\n", line))
            .unwrap_or_else(|| body_src.get("body").and_then(Value::as_str).unwrap_or("").to_string());

        match kind {
            "append" => files.entry(path.to_string()).or_default().push_str(&text),
            "full" => {
                files.insert(path.to_string(), text);
            }
            "section" => {
                files.entry(path.to_string()).or_default();
            }
            "task" => {
                files.entry(path.to_string()).or_default();
            }
            "task-edit" if is_task_patch(&text) => {
                // A task-edit line carrying a set/patch instead of a full
                // snapshot (`t`) is an edit of an existing card: apply it to
                // the last snapshot, since the catalog reader only reads `t`.
                let task_id = meta.get("task").and_then(Value::as_str).unwrap_or("");
                apply_task_root_edit(&mut files, Some(path), task_id, text.trim());
            }
            "task-edit" | "journal" => {
                files.entry(path.to_string()).or_default().push_str(&text);
            }
            _ => continue,
        }
    }
    files
}
// END_HUB_ROOM_FILES

// START_HUB_TASK_ROOT_EDIT
// contract:
//   input: files folded so far (path -> jsonl text), the edit event's raw path
//     when the publisher sent one, the task id from the task-root bag, and the
//     edit carrier line (a hubd set/patch event) or the rendered card body.
//   output: applies a set/patch edit to the last stored task snapshot (`t`) of
//     that id in the tasks.<node>.events.jsonl mirror and appends an updated
//     full-snapshot event the catalog reader parses; a body-only replace or an
//     unknown mirror is a no-op, never a guessed path.
// sideEffects: mutates only the in-memory folded files.
fn apply_task_root_edit(
    files: &mut BTreeMap<String, String>,
    path: Option<&str>,
    task_id: &str,
    edit_line: &str,
) {
    let Ok(edit) = serde_json::from_str::<Value>(edit_line) else { return };
    let Some(patch) = edit.get("patch").and_then(|p| p.as_object()) else { return };
    let line_id = edit
        .get("id")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .unwrap_or(task_id);
    if line_id.is_empty() {
        return;
    }

    // The explicit raw path when it names the event mirror, else the one
    // tasks.*.events.jsonl file already folded from this room's appends.
    let mirror = path
        .filter(|p| p.ends_with(".events.jsonl"))
        .map(str::to_string)
        .or_else(|| {
            files
                .keys()
                .find(|k| k.starts_with("tasks.") && k.ends_with(".events.jsonl"))
                .cloned()
        });
    let Some(mirror) = mirror else { return };
    let Some(text) = files.get(&mirror).cloned() else { return };

    let mut lines: Vec<String> = text.lines().map(str::to_string).collect();
    let mut updated: Option<Value> = None;
    for line in lines.iter().rev() {
        let Ok(event) = serde_json::from_str::<Value>(line) else { continue };
        let Some(t) = event.get("t") else { continue };
        if t.get("id").and_then(Value::as_str) != Some(line_id) {
            continue;
        }
        let mut snapshot = t.clone();
        if let Some(obj) = snapshot.as_object_mut() {
            for (key, value) in patch {
                obj.insert(key.clone(), value.clone());
            }
        }
        let mut new_event = serde_json::Map::new();
        new_event.insert("ev".to_string(), Value::String("set".to_string()));
        new_event.insert("id".to_string(), Value::String(line_id.to_string()));
        new_event.insert("t".to_string(), snapshot);
        updated = Some(Value::Object(new_event));
        break;
    }

    if let Some(new_event) = updated {
        if let Ok(serialized) = serde_json::to_string(&new_event) {
            lines.push(serialized);
            let mut joined = lines.join("\n");
            joined.push('\n');
            files.insert(mirror, joined);
        }
    }
}

// contract:
//   input: one folded line of a task-edit carrier.
//   output: true when the line is a hubd set/patch event (a patch object and no
//     full snapshot `t`) - an edit the catalog reader cannot apply on its own.
// sideEffects: none.
fn is_task_patch(text: &str) -> bool {
    let Ok(event) = serde_json::from_str::<Value>(text.trim()) else { return false };
    event.get("t").is_none() && event.get("patch").map(Value::is_object).unwrap_or(false)
}
// END_HUB_TASK_ROOT_EDIT

// START_HUB_ROOM_QUEUES
// contract:
//   input: events - one room's timeline, oldest first.
//   output: the queue files it carries as `queues/<role>.<origin>.queue.md`, blocks in
//     room order and in the hub's own block shape ("## <ts> · from <from>"). Empty
//     when the room is not a queue room (no create event names a role).
// sideEffects: none.
pub fn fold_queue_files(events: &[Value]) -> BTreeMap<String, String> {
    let role = events
        .iter()
        .filter_map(|e| e.get("content")?.get(QUEUE_CONTENT_KEY))
        .find_map(|q| q.get("role").and_then(Value::as_str))
        .unwrap_or("");
    let mut files = BTreeMap::new();
    if role.is_empty() {
        return files;
    }
    for event in events {
        if event.get("type").and_then(Value::as_str) != Some("m.room.message") {
            continue;
        }
        let Some(content) = event.get("content") else { continue };
        let Some(meta) = content.get(QUEUE_CONTENT_KEY) else { continue };
        let Some(body) = content.get("body").and_then(Value::as_str).filter(|b| !b.is_empty()) else {
            continue;
        };
        let field = |key: &str| meta.get(key).and_then(Value::as_str).unwrap_or("");
        let name = format!(
            "queues/{}.{}.queue.md",
            role,
            if field("origin").is_empty() { "mx" } else { field("origin") }
        );
        let text = files.entry(name).or_insert_with(String::new);
        text.push_str(&format!("## {} · from {}\n{}\n", field("ts"), field("from"), body));
    }
    files
}
// END_HUB_ROOM_QUEUES
// END_HUB_ROOM_CATALOG

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn append_full_and_section_fold_into_files() {
        let events = vec![
            json!({"type": "m.room.message", "content": {"body": "a\nb\n",
                HUB_CONTENT_KEY: {"kind": "append", "path": "journal.n.jsonl"}}}),
            json!({"type": "m.room.message", "content": {"body": "c\n",
                HUB_CONTENT_KEY: {"kind": "append", "path": "journal.n.jsonl"}}}),
            json!({"type": "m.room.message", "content": {"body": "# Card\nv1\n",
                HUB_CONTENT_KEY: {"kind": "full", "path": "projects/alpha.md"}}}),
            json!({"type": "m.room.message", "content": {"body": "# Card\nv2\n",
                HUB_CONTENT_KEY: {"kind": "full", "path": "projects/alpha.md"}}}),
            json!({"type": "m.room.message", "content": {"body": "edited",
                HUB_CONTENT_KEY: {"kind": "section", "path": "projects/beta.md", "section": "Digest"}}}),
            json!({"type": "m.room.message", "content": {"body": "a task card",
                HUB_CONTENT_KEY: {"kind": "task-root", "project": "alpha", "task": "n-1"}}}),
            json!({"type": "m.room.message", "content": {"body": "plain chat"}}),
        ];
        let files = fold_hub_files(&events);
        assert_eq!(files.get("journal.n.jsonl").map(String::as_str), Some("a\nb\nc\n"));
        assert_eq!(files.get("projects/alpha.md").map(String::as_str), Some("# Card\nv2\n"));
        assert_eq!(files.get("projects/beta.md").map(String::as_str), Some(""));
        assert_eq!(files.len(), 3);
    }

    #[test]
    fn a_queue_room_folds_into_its_queue_file() {
        let events = vec![
            json!({"type": "m.room.create", "content": {QUEUE_CONTENT_KEY: {"role": "dev"}}}),
            json!({"type": "m.room.message", "content": {"body": "run the tests",
                QUEUE_CONTENT_KEY: {"origin": "n1", "ts": "2026-12-04 15:09", "from": "head"}}}),
            json!({"type": "m.room.message", "content": {"body": "second",
                QUEUE_CONTENT_KEY: {"origin": "n1", "ts": "2026-12-04 15:10", "from": "dev"}}}),
        ];
        let files = fold_queue_files(&events);
        assert_eq!(
            files.get("queues/dev.n1.queue.md").map(String::as_str),
            Some("## 2026-12-04 15:09 · from head\nrun the tests\n## 2026-12-04 15:10 · from dev\nsecond\n")
        );
    }

    #[test]
    fn a_room_without_a_role_is_not_a_queue_room() {
        let events = vec![json!({"type": "m.room.message", "content": {"body": "x"}})];
        assert!(fold_queue_files(&events).is_empty());
    }

    #[test]
    fn replace_task_root_edit_applies_new_content() {
        let events = vec![
            json!({"type": "m.room.message", "content": {
                "body": "add",
                HUB_RAW_KEY: {"path": "tasks.n.events.jsonl",
                    "line": "{\"ev\":\"add\",\"id\":\"n-1\",\"t\":{\"id\":\"n-1\",\"text\":\"hub baseline task\",\"importance\":\"normal\"}}"},
                HUB_CONTENT_KEY: {"kind": "task-edit", "path": "tasks.n.events.jsonl"}
            }}),
            json!({"type": "m.room.message", "content": {
                "body": "* edited card",
                "m.relates_to": {"rel_type": "m.replace", "event_id": "$root"},
                "m.new_content": {
                    "body": "open · fixture-role · high · stamp",
                    HUB_CONTENT_KEY: {"kind": "task-root", "project": "hubfixture", "task": "n-1", "version": 2, "root": "$root"},
                    HUB_RAW_KEY: {"path": "tasks.n.events.jsonl",
                        "line": "{\"ev\":\"set\",\"id\":\"n-1\",\"keyed\":\"origin\",\"patch\":{\"importance\":\"high\"}}"}
                },
                HUB_CONTENT_KEY: {"kind": "task-root", "project": "hubfixture", "task": "n-1", "version": 2, "root": "$root"}
            }}),
        ];
        let files = fold_hub_files(&events);
        let mirror = files
            .get("tasks.n.events.jsonl")
            .expect("the task event mirror is folded");
        let high_line = mirror.lines().any(|l| {
            l.contains("\"t\"") && l.contains("n-1") && l.contains("\"importance\":\"high\"")
        });
        assert!(
            high_line,
            "m.replace task-root edit must fold the new high snapshot: {mirror}"
        );
    }

    #[test]
    fn task_edit_patch_line_updates_snapshot() {
        let events = vec![
            json!({"type": "m.room.message", "content": {
                "body": "add",
                HUB_RAW_KEY: {"path": "tasks.n.events.jsonl",
                    "line": "{\"ev\":\"add\",\"id\":\"n-1\",\"t\":{\"id\":\"n-1\",\"text\":\"hub baseline task\",\"importance\":\"normal\"}}"},
                HUB_CONTENT_KEY: {"kind": "task-edit", "path": "tasks.n.events.jsonl", "task": "n-1"}
            }}),
            json!({"type": "m.room.message", "content": {
                "body": "{\"ev\":\"set\",\"id\":\"n-1\",\"keyed\":\"origin\",\"patch\":{\"importance\":\"high\"}}",
                HUB_RAW_KEY: {"path": "tasks.n.events.jsonl",
                    "line": "{\"ev\":\"set\",\"id\":\"n-1\",\"keyed\":\"origin\",\"patch\":{\"importance\":\"high\"}}"},
                HUB_CONTENT_KEY: {"kind": "task-edit", "path": "tasks.n.events.jsonl", "task": "n-1", "version": 2, "root": "$root"}
            }}),
        ];
        let files = fold_hub_files(&events);
        let mirror = files
            .get("tasks.n.events.jsonl")
            .expect("the task event mirror is folded");
        let high_line = mirror.lines().any(|l| {
            l.contains("\"t\"") && l.contains("n-1") && l.contains("\"importance\":\"high\"")
        });
        assert!(
            high_line,
            "a task-edit set/patch line must fold the new high snapshot: {mirror}"
        );
    }
}
