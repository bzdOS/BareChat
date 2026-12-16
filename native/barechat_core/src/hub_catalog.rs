// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_HUB_CATALOG_CORE
/// purpose: The client's view of one hubd catalog, read from the catalog's own registries and
///   never from its tasks: the space name is the fleet space the shared `hub_rooms` policy fixes,
///   every project room comes from the projects registry (`projects/<slug>.md`) and every agent
///   contact from the roles registry (the queue files `queues/<role>.<node>.queue.md`). This is the
///   one implementation of the view (no second one on Dart or Python), so an offline run can
///   observe what the client shows without a homeserver, a token or a login.
/// input: `dir` - the hub catalog folder (BC_HUB_DIR); its `projects/` and `queues/` subfolders.
/// output: `HubCatalog { space, project_rooms, agent_contacts }` and `rows()` - the semantics rows
///   `(fleet-hub.space | project-room | agent-contact, value)` whose ids come from the
///   schema-generated `semantics_ids_g`. A missing registry folder is an empty registry, not an
///   error; a path that is not a directory is.
/// sideEffects: none - read-only directory listing, no hub writes, no network.
use std::collections::BTreeSet;
use std::path::Path;

use crate::semantics_ids_g::fleet_hub;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HubCatalog {
    /// The fleet space name the client shows for the hub.
    pub space: String,
    /// Project room slugs, one per project card in the catalog's projects registry.
    pub project_rooms: Vec<String>,
    /// Agent contacts, one per role in the catalog's queues registry.
    pub agent_contacts: Vec<String>,
}

impl HubCatalog {
    /// The semantics rows of the view, space first, then rooms and contacts in sorted order.
    pub fn rows(&self) -> Vec<(String, String)> {
        let mut rows = vec![(fleet_hub::SPACE.to_string(), self.space.clone())];
        rows.extend(
            self.project_rooms
                .iter()
                .map(|slug| (fleet_hub::PROJECT_ROOM.to_string(), slug.clone())),
        );
        rows.extend(
            self.agent_contacts
                .iter()
                .map(|role| (fleet_hub::AGENT_CONTACT.to_string(), role.clone())),
        );
        rows
    }
}

// START_HUB_CATALOG_REGISTRY
// contract:
//   input: dir - one registry folder; key_of - how a file name becomes a registry key (None skips it).
//   output: the sorted, de-duplicated keys of the regular files directly inside dir; a missing
//     folder is an empty registry (the hub has none of that kind yet), never an error.
// sideEffects: reads the directory only.
fn registry_keys(dir: &Path, key_of: impl Fn(&str) -> Option<String>) -> Vec<String> {
    let mut keys = BTreeSet::new();
    let Ok(entries) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    for entry in entries.flatten() {
        if !entry.file_type().map(|t| t.is_file()).unwrap_or(false) {
            continue;
        }
        if let Some(key) = key_of(&entry.file_name().to_string_lossy()) {
            keys.insert(key);
        }
    }
    keys.into_iter().collect()
}
// END_HUB_CATALOG_REGISTRY

/// A project card file `projects/<slug>.md` (history snapshots live in `projects/history/`, a
/// subfolder, and are not read: they are not the current registry).
fn project_slug(file: &str) -> Option<String> {
    file.strip_suffix(".md").filter(|s| !s.is_empty()).map(str::to_string)
}

/// A role queue file `queues/<role>.<node>.queue.md`; the role is the part before the first dot,
/// so a legacy `<role>.queue.md` (no node) names the same role.
fn role_name(file: &str) -> Option<String> {
    let stem = file.strip_suffix(".queue.md")?;
    let role = stem.split('.').next().unwrap_or(stem);
    (!role.is_empty()).then(|| role.to_string())
}

/// Read the client view of the hub catalog at `dir`.
pub fn read_hub_catalog(dir: &Path) -> Result<HubCatalog, String> {
    if !dir.is_dir() {
        return Err(format!("hub catalog: not a directory: {}", dir.display()));
    }
    Ok(HubCatalog {
        space: hub_rooms::FLEET_SPACE_NAME.to_string(),
        project_rooms: registry_keys(&dir.join("projects"), project_slug),
        agent_contacts: registry_keys(&dir.join("queues"), role_name),
    })
}
// END_HUB_CATALOG_CORE

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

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
}
