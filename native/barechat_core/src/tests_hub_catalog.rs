// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_TESTS_HUB_CATALOG
// purpose: prove the hub catalog view is registry-backed: the projects and roles
//   registries are what it shows, and the store's task file is not a source of the view
//   (a project or role that only the tasks name never appears).
// input: a temp hub folder built per test.
// output: pass/fail.
// sideEffects: temp files only, removed at the end of the test.
// END_TESTS_HUB_CATALOG
use crate::hub_catalog::read_hub_catalog;
use crate::semantics_ids_g::fleet_hub;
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
fn reads_the_registries_not_the_tasks() {
    let hub = TempDir::new("registries");
    let p = &hub.0;
    fs::create_dir_all(p.join("projects/history")).unwrap();
    fs::create_dir_all(p.join("queues")).unwrap();
    fs::write(p.join("projects/alpha.md"), "# alpha\n").unwrap();
    fs::write(p.join("projects/beta.md"), "# beta\n").unwrap();
    fs::write(p.join("projects/history/alpha-1.md"), "# old alpha\n").unwrap();
    fs::write(p.join("queues/dev.node-a.queue.md"), "").unwrap();
    fs::write(p.join("queues/owner.queue.md"), "").unwrap();
    fs::write(p.join("queues/README.md"), "not a queue\n").unwrap();
    // The store's tasks name things the registries do not hold: the view must not show them.
    fs::write(
        p.join("tasks.json"),
        r#"{"tasks":[{"project":"ghost","assignee":"ghost-role"}]}"#,
    )
    .unwrap();

    let c = read_hub_catalog(p).unwrap();
    assert_eq!(c.space, crate::hub_catalog::FLEET_SPACE_NAME);
    assert_eq!(c.project_rooms, vec!["alpha", "beta"]);
    assert_eq!(c.agent_contacts, vec!["dev", "owner"]);
    let rows = c.rows();
    assert_eq!(rows[0], (fleet_hub::SPACE.to_string(), c.space));
    assert!(rows.contains(&(fleet_hub::PROJECT_ROOM.to_string(), "alpha".to_string())));
    assert!(rows.contains(&(fleet_hub::AGENT_CONTACT.to_string(), "dev".to_string())));
    assert!(!rows.iter().any(|(_, v)| v == "ghost" || v == "ghost-role"));
}
