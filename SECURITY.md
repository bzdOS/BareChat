<!--
SPDX-FileCopyrightText: 2019-Present Christian Kußowski
SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat

SPDX-License-Identifier: AGPL-3.0-or-later
-->

# Security Policy

If you believe you have discovered a security vulnerability in BareChat, **do not
open a public issue**.

Report it privately through the repository's Security tab:

https://github.com/bzdOS/BareChat/security/advisories/new

The following information helps a lot:

- Clear steps to reproduce
- The version you are using, and how you installed it
- The affected platforms

## Scope

BareChat is a client. Most of its cryptography and Matrix protocol handling comes
from [`matrix-rust-sdk`](https://github.com/matrix-org/matrix-rust-sdk) and
[vodozemac](https://github.com/matrix-org/vodozemac), not from this repository.
If the flaw is in the SDK or in the Matrix specification itself, please report it
to the Matrix.org security team (https://matrix.org/security-disclosure-policy/)
so every client benefits — and feel free to tell us as well, so we can pick up
the fix.

Issues that *are* in scope here: the FFI boundary in
`lib/barechat/backend/`, local storage and key handling in the app layer, the
Rust crate under `native/barechat_core/`, deep-link and intent handling, app
lock, and anything in the build or packaging pipeline.

## Expectations

BareChat is maintained by volunteers, in the open, and is provided without
warranty. There is no bug bounty. We will respond as quickly as we reasonably
can and will credit you in the advisory unless you ask us not to.

Because no public release channel exists yet, there is no supported-versions
table: only `main` is maintained.
