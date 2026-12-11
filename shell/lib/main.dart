// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Thin platform shell entrypoint.
//
// The shell runner provides the platform window/runner and hosts the shared
// BareChat client. All backend, Matrix core and process lifecycle live in the
// shared `barechat` package (`package:barechat/main.dart`); the shell itself
// contains no client logic and no tests — the common barechat test set is the
// single test layer.
import 'package:barechat/main.dart' as barechat_app;

void main(List<String> args) => barechat_app.main(args);
