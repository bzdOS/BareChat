// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Link-time settings that must survive whoever invokes cargo.
//!
//! Google Play rejects an app whose 64-bit native libraries are not aligned to
//! at least 16 KB. Ours are, and until now that was luck rather than a
//! statement: the flag lived in `.cargo/config.toml` as
//! `[target.<triple>] rustflags`, and cargokit — which is what actually builds
//! this crate for Android — sets `CARGO_ENCODED_RUSTFLAGS` itself. By Cargo's
//! precedence rules that REPLACES the target rustflags rather than merging with
//! them, so the flag never reached the linker. The alignment passed anyway
//! because NDK r27's lld defaults to 16 KB for Android targets. A guarantee that
//! rests on a default in a toolchain we do not pin is not a guarantee; it is a
//! coincidence that has not stopped yet.
//!
//! `cargo:rustc-link-arg` is emitted by the build script and appended to the
//! link line, so it applies whoever set RUSTFLAGS and whatever they set it to.
//! That is the whole reason for choosing it over the config file.
//!
//! Verified by changing the value rather than by reading the code: built with
//! 64 KB and the ELF program headers reported p_align 0x10000, built with 16 KB
//! and they report 0x4000. A flag that is being ignored cannot do that.

fn main() {
    println!("cargo:rerun-if-changed=build.rs");

    let target = std::env::var("TARGET").unwrap_or_default();
    if target.contains("-android") {
        // 16384 and not more: over-aligning wastes address space in every
        // process that loads the library, and Play asks for "at least", not
        // "as much as possible".
        println!("cargo:rustc-link-arg=-Wl,-z,max-page-size=16384");
    }
}
