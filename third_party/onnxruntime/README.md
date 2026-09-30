<!--
SPDX-FileCopyrightText: 2019-Present Contributors to BareChat

SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ONNX Runtime 1.22.0 (win-x64), vendored for the offline Windows build

The `flutter_onnxruntime` plugin resolves the ONNX Runtime **at CMake
configure time** by downloading it
(`third_party/flutter_onnxruntime/windows/CMakeLists.txt`, the
`file(DOWNLOAD ...)` of
`onnxruntime-win-${ARCH}-${VERSION}.zip` from the Microsoft release). The
build guest has no NAT, so that download is the reason a freshly cloned tree
cannot configure there: `C:\barechat-canon` only ever built because the
runtime was already sitting in its `build/` tree from an earlier online run.

This directory is that runtime, committed so the clone is self-sufficient.

## What is here, and what is deliberately not

23 files, 13 488 049 bytes (12.86 MiB) — `include/`, `lib/` and the
release's root files, **without the two `.pdb` files**. Those are
`onnxruntime.pdb` (341.11 MB) and `onnxruntime_providers_shared.pdb`
(0.39 MB): 341.5 MB, 96% of the 354.37 MB archive, and pure debugger
symbols. The Windows linker never reads them. Dropping them is what keeps
the payload inside the 20 MB bar this was given; the cost is that a native
stack trace in a debug build will be less precise.

## Provenance

Upstream release, downloaded unmodified and extracted with no patching:

    https://github.com/microsoft/onnxruntime/releases/download/v1.22.0/onnxruntime-win-x64-1.22.0.zip

The archive's own `VERSION_NUMBER` is `1.22.0`, and `GIT_COMMIT_ID` is kept
alongside it, so the exact upstream build is recoverable from the tree
itself. Licence is MIT, Copyright (c) Microsoft Corporation — the `LICENSE`
file in this directory is the upstream one, verbatim.

`sha256sum` over this directory reproduces the upstream hashes; the 1.22.0
release is unchanged upstream, and these were spot-checked against the copy
the guest was actually building against
(`onnxruntime.dll`, `onnxruntime_c_api.h`, `onnxruntime.lib`,
`VERSION_NUMBER` — all four identical).

## How build.ps1 uses it

`tool/windows/build.ps1` materialises this directory into
`build\windows\x64\plugins\flutter_onnxruntime\onnxruntime\onnxruntime-win-x64-1.22.0`
before the build, which is exactly the path the plugin's CMake looks at
(`ONNXRUNTIME_DOWNLOAD_DIR` is the plugin's binary dir, and the configure
step short-circuits when
`.../include/onnxruntime_cxx_api.h` already exists). The headers
(`include/onnxruntime_cxx_api.h`) and the link inputs (`lib/onnxruntime.lib`,
`lib/onnxruntime_providers_shared.lib`) plus the runtime DLL are what the
build and the shipped bundle need; the pdb files are not among them.
