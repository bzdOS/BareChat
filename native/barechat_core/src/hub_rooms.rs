// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_HUB_ROOMS_CORE_POLICY
/// purpose: Recognise hubd-provisioned Matrix rooms in the client core and build their canonical
///   identity plus display face through the shared `hub_rooms` policy crate — the same
///   implementation the replication server uses — so hub aliases, names, topics and avatar kinds
///   are never hand-copied into the client. This is the read/adapter side: the shared crate is
///   provisioning and pure policy (it builds the canonical identifiers and faces but does not
///   parse incoming sync ids), and the vendored copy is byte-identical to the verified upstream
///   pin, so the thin Matrix alias/id extraction stays here while every policy value is delegated.
/// input: a synced room's canonical directory alias (`#local:domain`), its room id
///   (`!local:domain`), and an optional hub project card digest (`None` without a hub directory).
/// output: a serialisable `HubRoomView` for project / owner-decisions / fleet-space hub rooms,
///   else `None` for ordinary Matrix rooms. No FFI or JSON snapshot is changed by this module;
///   surfacing the view through room_json/FFI/Dart is the separate thin-shell step.
/// sideEffects: none — pure string extraction and `hub_rooms` policy calls, no I/O, no Matrix SDK.

use serde::Serialize;

// Read-side Matrix protocol forms of the identifiers `hub_rooms` constructs. The shared crate
// emits these (project_alias/legacy_project_alias/project_room_id/owner_alias/space_alias/...); it
// exposes no parser and the vendor copy must not be forked, so the minimal sigil/local-part
// recognition lives here. These are wire syntax only — no display name, topic, alias policy or
// avatar rule is duplicated; all of those come from `hub_rooms` below.
const DIR_PROJ_PREFIX: &str = "#proj-"; // hub_rooms::project_alias local part
const DIR_LEGACY_PREFIX: &str = "#hub-"; // format!("#{}", hub_rooms::PROJECT_ROOM_PREFIX)
const ID_PROJECT_PREFIX: &str = "!hub-"; // format!("!{}", hub_rooms::PROJECT_ROOM_PREFIX)
const OWNER_ALIAS_PREFIX: &str = "#owner-decisions"; // hub_rooms::owner_alias local part
const OWNER_ID_PREFIX: &str = "!owner-decisions"; // hub_rooms::owner_room_id local part
const SPACE_ID_PREFIX: &str = "!fleet-space"; // hub_rooms::fleet_space_room_id local part

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct HubRoomView {
    /// "project" | "owner" | "space"
    pub kind: String,
    /// Project slug; `None` for the fixed owner/space rooms.
    pub slug: Option<String>,
    /// Synthetic hub domain (the Matrix server part of the alias/id).
    pub domain: String,
    /// Current canonical directory alias from the shared identity policy.
    pub canonical_alias: String,
    /// The synced Matrix room id this view was built from.
    pub room_id: String,
    pub name: String,
    pub topic: String,
    /// Avatar kind the shared dressing policy assigns, if any.
    pub avatar_kind: Option<String>,
}

/// Split a Matrix `#local:domain` alias or `!local:domain` room id at the first colon.
fn split_local_domain(s: &str) -> (&str, &str) {
    match s.find(':') {
        Some(i) => (&s[..i], &s[i + 1..]),
        None => (s, ""),
    }
}

/// Classify one synced room and build its shared-policy view. Returns `None` for non-hub rooms.
pub fn hub_room_view(
    canonical_alias: Option<&str>,
    room_id: &str,
    card: Option<&str>,
) -> Option<HubRoomView> {
    let (alias_local, alias_domain) = canonical_alias.map(split_local_domain).unwrap_or(("", ""));
    let (id_local, id_domain) = split_local_domain(room_id);
    let domain = if !alias_domain.is_empty() {
        alias_domain
    } else {
        id_domain
    };

    // Project room: current `#proj-<slug>:<d>` or legacy `#hub-<slug>:<d>` directory alias, or the
    // deterministic `!hub-<slug>:<d>` room id. All three map to one slug and the current canonical
    // alias, so a legacy-fed hub room is not doubled.
    let slug = alias_local
        .strip_prefix(DIR_PROJ_PREFIX)
        .or_else(|| alias_local.strip_prefix(DIR_LEGACY_PREFIX))
        .or_else(|| id_local.strip_prefix(ID_PROJECT_PREFIX));
    if let Some(slug) = slug {
        if !slug.is_empty() {
            let face = hub_rooms::project_face(slug, card);
            let avatar_kind = hub_rooms::project_avatar(face.name.as_str())
                .map(|a| a.kind.to_string());
            let canonical_alias = if domain.is_empty() {
                hub_rooms::project_alias(slug)
            } else {
                hub_rooms::project_alias_in(slug, domain)
            };
            return Some(HubRoomView {
                kind: "project".to_string(),
                slug: Some(slug.to_string()),
                domain: domain.to_string(),
                canonical_alias,
                room_id: room_id.to_string(),
                name: face.name,
                topic: face.topic,
                avatar_kind,
            });
        }
    }

    // Fixed owner-decisions room: `#owner-decisions:<d>` alias or `!owner-decisions:<d>` id.
    if alias_local.starts_with(OWNER_ALIAS_PREFIX) || id_local.starts_with(OWNER_ID_PREFIX) {
        return Some(HubRoomView {
            kind: "owner".to_string(),
            slug: None,
            domain: domain.to_string(),
            canonical_alias: hub_rooms::owner_alias(domain),
            room_id: room_id.to_string(),
            name: hub_rooms::OWNER_ROOM_NAME.to_string(),
            topic: hub_rooms::OWNER_ROOM_TOPIC.to_string(),
            avatar_kind: Some(hub_rooms::OWNER_AVATAR_KIND.to_string()),
        });
    }

    // Fleet space: the localised `#<Флот>:<d>` directory alias (token from the shared crate) or the
    // language-independent `!fleet-space:<d>` room id.
    let space_alias_token = hub_rooms::FLEET_SPACE_ALIAS;
    if alias_local.contains(space_alias_token) || id_local.starts_with(SPACE_ID_PREFIX) {
        return Some(HubRoomView {
            kind: "space".to_string(),
            slug: None,
            domain: domain.to_string(),
            canonical_alias: hub_rooms::space_alias(domain),
            room_id: room_id.to_string(),
            name: hub_rooms::FLEET_SPACE_NAME.to_string(),
            topic: hub_rooms::FLEET_SPACE_TOPIC.to_string(),
            avatar_kind: Some(hub_rooms::SPACE_AVATAR_KIND.to_string()),
        });
    }

    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn project_room_new_alias_and_id() {
        let v = hub_room_view(Some("#proj-alpha:hubd"), "!hub-alpha:hubd", None)
            .expect("project hub room");
        assert_eq!(v.kind, "project");
        assert_eq!(v.slug.as_deref(), Some("alpha"));
        assert_eq!(v.domain, "hubd");
        // No hub card: the shared face falls back to the slug for both name and topic.
        assert_eq!(v.name, "alpha");
        assert_eq!(v.topic, "alpha");
        assert_eq!(v.canonical_alias, hub_rooms::project_alias_in("alpha", "hubd"));
        assert_eq!(v.canonical_alias, "#proj-alpha:hubd");
        assert_eq!(v.avatar_kind.as_deref(), Some(hub_rooms::PROJECT_AVATAR_KIND));
    }

    #[test]
    fn legacy_alias_maps_to_canonical_project_identity() {
        // A legacy #hub-<slug> directory alias and the !hub- room id describe the same project;
        // the core reports the current #proj- canonical alias from the shared policy.
        let v = hub_room_view(Some("#hub-alpha:hubd"), "!hub-alpha:hubd", None)
            .expect("legacy project hub room");
        assert_eq!(v.kind, "project");
        assert_eq!(v.slug.as_deref(), Some("alpha"));
        assert_eq!(v.canonical_alias, "#proj-alpha:hubd");
        assert_eq!(v.canonical_alias, hub_rooms::project_alias_in("alpha", "hubd"));
    }

    #[test]
    fn project_room_id_without_alias() {
        let v = hub_room_view(None, "!hub-alpha:hubd", None).expect("recognised by room id");
        assert_eq!(v.kind, "project");
        assert_eq!(v.slug.as_deref(), Some("alpha"));
        assert_eq!(v.room_id, "!hub-alpha:hubd");
    }

    #[test]
    fn owner_decisions_room_uses_shared_name() {
        let v = hub_room_view(Some("#owner-decisions:hubd"), "!owner-decisions:hubd", None)
            .expect("owner hub room");
        assert_eq!(v.kind, "owner");
        assert_eq!(v.slug, None);
        assert_eq!(v.name, hub_rooms::OWNER_ROOM_NAME);
        assert_eq!(v.topic, hub_rooms::OWNER_ROOM_TOPIC);
        assert_eq!(v.canonical_alias, hub_rooms::owner_alias("hubd"));
        assert_eq!(v.avatar_kind.as_deref(), Some(hub_rooms::OWNER_AVATAR_KIND));
    }

    #[test]
    fn fleet_space_room_uses_shared_name() {
        let v = hub_room_view(Some("#Флот:hubd"), "!fleet-space:hubd", None)
            .expect("fleet space hub room");
        assert_eq!(v.kind, "space");
        assert_eq!(v.slug, None);
        assert_eq!(v.name, hub_rooms::FLEET_SPACE_NAME);
        assert_eq!(v.topic, hub_rooms::FLEET_SPACE_TOPIC);
        assert_eq!(v.canonical_alias, hub_rooms::space_alias("hubd"));
        assert_eq!(v.avatar_kind.as_deref(), Some(hub_rooms::SPACE_AVATAR_KIND));
    }

    #[test]
    fn ordinary_and_garbage_rooms_are_not_hub_views() {
        assert!(hub_room_view(Some("#general:hubd"), "!abc123:hubd", None).is_none());
        assert!(hub_room_view(None, "!room:server", None).is_none());
        assert!(hub_room_view(None, "not-a-matrix-id", None).is_none());
        assert!(hub_room_view(Some("#proj-:hubd"), "!x:hubd", None).is_none());
    }
}
// END_HUB_ROOMS_CORE_POLICY
