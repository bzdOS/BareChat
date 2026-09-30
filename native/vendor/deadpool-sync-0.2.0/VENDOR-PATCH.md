# Vendored patch: deadpool-sync 0.2.0

BareChat carries a patched copy of `deadpool-sync` 0.2.0 because the crate
cannot be upgraded and its teardown path panics.

## Origin

- Crate: `deadpool-sync` 0.2.0, `crates.io` registry
  (`registry+https://github.com/rust-lang/crates.io-index`), MIT OR Apache-2.0
- Pulled in transitively by `matrix-sdk-sqlite` 0.18.0, which implements
  deadpool's `Manager` for `rusqlite` and drives the SQLite pool through
  `deadpool_sync::SyncWrapper` (`matrix-sdk-sqlite-0.18.0/src/connection.rs`).
- Upstream `src/lib.rs`, sha256
  `a85880d9911baa81f3f110393b38a1e1a3adc7cb8b1f7279b43c273f85689adc`.
- Only `src/lib.rs` differs from the registry copy; every other file is
  byte-identical.

## Why an upgrade is not an option

`cargo update -p deadpool-sync --dry-run` reports `Locking 0 packages`, and the
registry has no newer release at all — 0.2.0 is the latest published version.
`--precise 0.3.0` and `--precise 0.4.0` both fail because those versions do not
exist. There is nothing to move to.

## The defect

`SyncWrapper::new` panicked when the runtime was cancelled while the pool was
creating an object:

```rust
Err(SpawnBlockingError::Cancelled) => panic!("Task has been cancelled"),
```

This is reachable at process teardown: the pool refills an object it has just
dropped while the runtime is already shutting down, the creation is cancelled,
and a process that has already finished its work is killed. It is a race, so it
did not reproduce on demand — measured over `login` → exit batches it hit 8 of
20, then 1 of 6, then 0 of 12, roughly a quarter of runs. The same defect
appeared in the console scenario passes as 1 occurrence in window #3 pass #1
and 3 in pass #2.

Note the panic was only ever reached through the pool's *use*, not its
creation: a `versions` command (client and store built, no database write)
never panicked, while `login` (first store write, i.e. first checkout) did.

## The patch

A cancelled creation now yields an empty wrapper instead of panicking. That is
the crate's own representation of "no object": `obj` is an `Option<T>`, and
`interact()` already maps a missing object to `InteractError::Cancelled`. The
next `interact()` therefore reports the cancellation as an ordinary error and it
reaches the caller. No public API changes, no behaviour change on the success
path, and the factory's own error type `E` still carries real failures.

The `Panic` arm is left alone on purpose: an object factory that panics is a
genuine bug and this patch is about teardown cancellation, not about swallowing
panics.

## Removing this override

`[patch.crates-io]` in `native/barechat_core/Cargo.toml` points at this
directory. If a future `deadpool-sync` release lands and turns out to handle
cancellation gracefully, delete the `[patch.crates-io]` block and this directory
together; the registry copy will then be used unchanged.
