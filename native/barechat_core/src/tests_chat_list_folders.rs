// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: Behaviour tests of the folder names the chat list state carries:
//!   the distinct folder labels of the config, sorted, so the UI lists them
//!   without ordering anything itself.

use crate::chat_list::*;

const NOW: i64 = 1_780_000_000_000;

fn cfg_with(folders: &[(&str, &str)]) -> ChatListConfig {
    ChatListConfig {
        folders: folders.iter().map(|(r, f)| (r.to_string(), f.to_string())).collect(),
        ..Default::default()
    }
}

#[test]
fn folder_names_are_sorted_and_distinct() {
    let m = ChatListModel::new(Some("@me:x".into()));
    let cfg = cfg_with(&[("!a:x", "Work"), ("!b:x", "Family"), ("!c:x", "Work"), ("!d:x", "Archive")]);
    assert_eq!(m.state(&cfg, NOW).folders, vec!["Archive", "Family", "Work"]);
}

#[test]
fn no_folders_gives_an_empty_list() {
    let m = ChatListModel::new(None);
    assert!(m.state(&ChatListConfig::default(), NOW).folders.is_empty());
}

#[test]
fn folder_names_survive_the_state_json() {
    let m = ChatListModel::new(None);
    let cfg = r#"{"folders":{"!a:x":"b","!b:x":"a"}}"#;
    let v: serde_json::Value = serde_json::from_str(&chat_list_state_json(&m, cfg, NOW)).unwrap();
    assert_eq!(v["state"]["folders"], serde_json::json!(["a", "b"]));
}
