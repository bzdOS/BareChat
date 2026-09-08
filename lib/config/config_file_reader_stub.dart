// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Web build of [readLocalConfigJson] — see config_file_reader.dart. There is
/// no portable "file next to the binary" concept on web (the app runs inside
/// a browser sandbox with no filesystem access), and `AppSettings.init`
/// already covers web's own config.json loading via a relative HTTP GET
/// (config.json served alongside the app). So this half of the conditional
/// import is a deliberate no-op, not a stand-in for a missing feature.
Future<String?> readLocalConfigJson() async => null;
