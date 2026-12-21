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
        let Some(meta) = content.get(HUB_CONTENT_KEY) else { continue };

        // Path: try new format from net.hubd.raw.path, old format fallback to meta.path
        let path = content
            .get(HUB_RAW_KEY)
            .and_then(|raw| raw.get("path").and_then(Value::as_str))
            .filter(|p| !p.is_empty())
            .or_else(|| meta.get("path").and_then(Value::as_str))
            .filter(|p| !p.is_empty());

        let Some(path) = path else { continue };

        // Text: raw.line + '\n' in new format, otherwise fallback to content.body
        let text = content
            .get(HUB_RAW_KEY)
            .and_then(|raw| raw.get("line").and_then(Value::as_str))
            .map(|line| format!("{}\n", line))
            .unwrap_or_else(|| content.get("body").and_then(Value::as_str).unwrap_or("").to_string());

        match meta.get("kind").and_then(Value::as_str).unwrap_or("") {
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
            "task-edit" | "journal" => {
                files.entry(path.to_string()).or_default().push_str(&text);
            }
            _ => continue,
        }
    }
    files
}
// END_HUB_ROOM_FILES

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
}
