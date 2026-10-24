// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-AUTH-019: read a local `config.json` on native platforms, without
/// ever letting a `dart:io` import reach the web build (where `dart:io`
/// fails to resolve at all). `dart.library.io` is available on every target
/// this app ships for except web, so the conditional import below always
/// selects the real file-reading implementation on Android/iOS/Linux/
/// macOS/Windows and the no-op stub only on web — where AppSettings.init's
/// existing `kIsWeb` branch already reads config.json a different way (a
/// relative HTTP GET, since there's no local filesystem to read on web).
export 'config_file_reader_stub.dart'
    if (dart.library.io) 'config_file_reader_io.dart';
