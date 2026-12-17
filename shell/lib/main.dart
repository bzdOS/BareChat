// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SHELL_MAIN
/// purpose: Thin shell entrypoint: forwards to the shared BareChat client.
/// intent: The shell hosts the client but owns no logic; the single test
///   layer is the common barechat test set.
// END_SHELL_MAIN
library;

import 'package:barechat/main.dart' as barechat_app;

void main(List<String> args) => barechat_app.main(args);
