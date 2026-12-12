// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// SharedPreferences keys that are NOT rows of requirements/settings.xml, so
/// `SettingKeys` (generated, lib/barechat/generated/settings.g.dart) does not
/// have them. Hand-listed on purpose: each is read and written by dedicated
/// AppState members rather than through boolOf/setBool, and adding them to
/// settings.xml would make them rows on the settings page.
///
/// Use these instead of string literals; scripts/check_pref_key_literals.py
/// fails on a literal key at a call site.
abstract final class PrefKeys {
  static const String appLocale = 'app_locale';
  static const String manualOrder = 'manual_order';
  static const String wallpaperPath = 'wallpaper_path';
  static const String themeMode = 'theme_mode';
  static const String roomListFilter = 'room_list_filter';
  static const String unreadRooms = 'unread_rooms';

  /// "Continue without an account" was chosen on the sign-in form.
  static const String localMode = 'local_mode';
}
