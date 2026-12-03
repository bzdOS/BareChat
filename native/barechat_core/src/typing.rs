// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Typing users of one sync room update: the `m.typing` ephemeral event's
/// `user_ids`, minus the own account (the UI never shows "you are typing").
pub(crate) fn typing_user_ids_excluding_self(
    ephemeral: impl IntoIterator<Item = serde_json::Value>,
    own: Option<&str>,
) -> Vec<String> {
    let mut ids: Vec<String> = Vec::new();
    for val in ephemeral {
        if val.get("type").and_then(|t| t.as_str()) == Some("m.typing") {
            if let Some(arr) = val.pointer("/content/user_ids").and_then(|v| v.as_array()) {
                ids = arr.iter().filter_map(|u| u.as_str().map(String::from)).collect();
            }
        }
    }
    if let Some(me) = own {
        ids.retain(|u| u != me);
    }
    ids
}

#[cfg(test)]
mod typing_tests {
    use super::typing_user_ids_excluding_self;
    #[test]
    fn drops_own_user_keeps_others() {
        let ev = serde_json::json!({"type":"m.typing","content":{"user_ids":["@me:x","@a:x","@b:x"]}});
        assert_eq!(typing_user_ids_excluding_self(vec![ev], Some("@me:x")), vec!["@a:x", "@b:x"]);
    }
    #[test]
    fn ignores_other_event_types() {
        let ev = serde_json::json!({"type":"m.receipt","content":{"user_ids":["@a:x"]}});
        assert!(typing_user_ids_excluding_self(vec![ev], None).is_empty());
    }
}
