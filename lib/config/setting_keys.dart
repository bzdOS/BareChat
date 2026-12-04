// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:barechat/config/config_file_reader.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// The only legacy FluffyChat settings BareChat still consumes.
///
/// Everything else from upstream FluffyChat was either moved into the
/// codegen settings pipeline (requirements/settings.xml → AppState) or
/// dropped as dead. `applicationName` and `colorSchemeSeedInt` are read
/// by a few legacy widgets that are not part of the barechat module.
enum AppSettings<T> {
  applicationName<String>('chat.barechat.application_name', 'BareChat'),
  // colorSchemeSeed stored as ARGB int
  colorSchemeSeedInt<int>('chat.fluffy.color_scheme_seed', 0xFF5625BA),
  // REQ-AUTH-019: a custom homeserver-list URL, applied on the login screen
  // (lib/barechat/ui/login.dart) instead of the built-in "Quick servers".
  // Settable via config.json (see AppSettings.init below — a relative HTTP
  // GET on web, a local file next to the binary/launch directory on
  // Android/iOS/Linux/macOS/Windows via config_file_reader.dart's
  // conditional import) or in-app, persisted the same way as every other
  // setting here (SharedPreferences).
  homeserverListUrl<String>('chat.barechat.homeserver_list_url', ''),
  // Developer setting: show the core live-log overlay in release builds too
  // (debug and profile builds always show it). Read once at startup.
  coreLogOverlay<bool>('chat.barechat.core_log_overlay', false);

  final String key;
  final T defaultValue;

  const AppSettings(this.key, this.defaultValue);

  static SharedPreferences get store => _store!;
  static SharedPreferences? _store;

  static Future<SharedPreferences> init({bool loadWebConfigFile = true}) async {
    if (AppSettings._store != null) return AppSettings.store;

    final store = AppSettings._store = await SharedPreferences.getInstance();

    if (loadWebConfigFile) {
      try {
        // REQ-AUTH-019: web reads config.json via a relative HTTP GET (it's
        // served alongside the app itself); every other platform has no such
        // "current page" to resolve a relative URL against, but does have a
        // real filesystem, so readLocalConfigJson (config_file_reader.dart's
        // conditional import — dart:io on native, a no-op stub on web, never
        // both in the same compiled output) checks for a local file instead.
        // Previously this whole block only ever ran `if (kIsWeb)`, so
        // config.json had no effect at all on Android/iOS/Linux/macOS/
        // Windows regardless of where it was placed.
        final configJsonString = kIsWeb
            ? utf8.decode((await http.get(Uri.parse('config.json'))).bodyBytes)
            : await readLocalConfigJson();
        if (configJsonString == null) return store;
        final configJson =
            json.decode(configJsonString) as Map<String, Object?>;
        for (final setting in AppSettings.values) {
          if (store.get(setting.key) != null) continue;
          final configValue = configJson[setting.name];
          if (configValue == null) continue;
          if (configValue is String && setting.defaultValue is String) {
            await store.setString(setting.key, configValue);
          }
          if (configValue is int && setting.defaultValue is int) {
            await store.setInt(setting.key, configValue);
          }
          if (configValue is bool && setting.defaultValue is bool) {
            await store.setBool(setting.key, configValue);
          }
        }
      } on FormatException catch (_) {
        debugPrint('[ConfigLoader] config.json not found');
      } catch (e) {
        debugPrint('[ConfigLoader] config.json not found $e');
      }
    }

    return store;
  }
}

extension AppSettingsStringExtension on AppSettings<String> {
  String get value => AppSettings.store.getString(key) ?? defaultValue;
  Future<void> setValue(String v) => AppSettings.store.setString(key, v);
}

extension AppSettingsIntExtension on AppSettings<int> {
  int get value => AppSettings.store.getInt(key) ?? defaultValue;
}

extension AppSettingsBoolExtension on AppSettings<bool> {
  bool get value => AppSettings.store.getBool(key) ?? defaultValue;
}
