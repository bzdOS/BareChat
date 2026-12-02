#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_CHECK_FFI_SNAPSHOT
# purpose: Fail when the exported FFI surface changed without regenerating the snapshot.
# intent: Same pattern as check_schema_gen.py: one command, one summary line.
# context: usage is check_ffi_snapshot.py [args of ffi_snapshot.py]. Delegates to
#   ffi_snapshot.py --check.
# END_CHECK_FFI_SNAPSHOT

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ffi_snapshot  # noqa: E402

if __name__ == "__main__":
    sys.exit(ffi_snapshot.main([sys.argv[0], "--check"] + sys.argv[1:]))
