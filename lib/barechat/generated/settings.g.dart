// GENERATED from requirements/settings.xml
// GENERATED CODE — DO NOT EDIT BY HAND.
// Source: requirements/settings.xml
// Regenerate with: dart run tool/gen.dart
// ignore_for_file: type=lint,public_member_api_docs,constant_identifier_names

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One row in the App Settings page (generated from settings.xml).
class BcSettingRow {
  final String key;
  final String type; // "bool" | "double" | "string"
  final num
  defaultValue; // bool: 0/1, double: value, string: unused (see stringDefault)
  final String stringDefault; // only meaningful when type == "string"
  final num? desktopDefault; // double: the desktop value, when it differs
  final double min, max;
  final int divisions;
  final String label;
  final String icon;
  final String page; // "settings" | "media" | "platform"
  const BcSettingRow({
    required this.key,
    required this.type,
    this.defaultValue = 0,
    this.desktopDefault,
    this.stringDefault = '',
    this.min = 0,
    this.max = 1,
    this.divisions = 0,
    required this.label,
    required this.icon,
    this.page = 'settings',
  });

  /// The value of a setting nobody has chosen, on this platform.
  num get unchosen =>
      desktopDefault != null &&
          (defaultTargetPlatform == TargetPlatform.linux ||
              defaultTargetPlatform == TargetPlatform.windows ||
              defaultTargetPlatform == TargetPlatform.macOS)
      ? desktopDefault!
      : defaultValue;
}

/// All settings, grouped by settings-page section (generated).
const List<BcSettingRow> kSettings = [
  BcSettingRow(
    key: 'fontSize',
    type: 'double',
    defaultValue: 14,
    desktopDefault: 13,
    min: 11,
    max: 22,
    label: 'Message font size',
    icon: 'format_size',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'compactMode',
    type: 'bool',
    defaultValue: 0,
    label: 'Compact mode',
    icon: 'space_dashboard',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'autoImages',
    type: 'bool',
    defaultValue: 1,
    label: 'Auto-load images',
    icon: 'image',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'showCaptions',
    type: 'bool',
    defaultValue: 1,
    label: 'Show image captions',
    icon: 'subtitles',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'linkPreviews',
    type: 'bool',
    defaultValue: 0,
    label: 'Show link previews',
    icon: 'link',
    page: 'media',
  ),
  BcSettingRow(
    key: 'previewLines',
    type: 'double',
    defaultValue: 8,
    min: 1,
    max: 15,
    divisions: 14,
    label: 'Message preview lines',
    icon: 'subject',
    page: 'media',
  ),
  BcSettingRow(
    key: 'bubbleRadius',
    type: 'double',
    defaultValue: 14,
    min: 4,
    max: 20,
    divisions: 8,
    label: 'Bubble radius',
    icon: 'rounded_corner',
    page: 'media',
  ),
  BcSettingRow(
    key: 'stickerSize',
    type: 'double',
    defaultValue: 100,
    min: 50,
    max: 150,
    divisions: 10,
    label: 'Sticker size',
    icon: 'auto_awesome',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'chatAvatarSize',
    type: 'double',
    defaultValue: 16,
    min: 12,
    max: 28,
    divisions: 4,
    label: 'Chat avatar size',
    icon: 'aspect_ratio',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'roomListSidebar',
    type: 'bool',
    defaultValue: 0,
    label: 'Room list sidebar on wide screens',
    icon: 'view_sidebar',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'sidebarWidth',
    type: 'double',
    defaultValue: 340,
    min: 260,
    max: 560,
    divisions: 30,
    label: 'Room list sidebar width',
    icon: 'border_vertical',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'spacesSidebar',
    type: 'bool',
    defaultValue: 0,
    label: 'Spaces sidebar (sub-spaces) on wide screens',
    icon: 'account_tree',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'spacesSidebarWidth',
    type: 'double',
    defaultValue: 220,
    min: 160,
    max: 300,
    divisions: 14,
    label: 'Spaces sidebar width',
    icon: 'border_vertical',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'hideRead',
    type: 'bool',
    defaultValue: 0,
    label: 'Hide read rooms',
    icon: 'mark_email_read',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'hideLowPrio',
    type: 'bool',
    defaultValue: 0,
    label: 'Hide low priority',
    icon: 'low_priority',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'publicGroups',
    type: 'bool',
    defaultValue: 1,
    label: 'Public group browsing',
    icon: 'group',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'emojiAutocomplete',
    type: 'bool',
    defaultValue: 1,
    label: 'Emoji autocomplete',
    icon: 'emoji_emotions',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'sendReadReceipts',
    type: 'bool',
    defaultValue: 1,
    label: 'Send read receipts',
    icon: 'done_all',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'allowErase',
    type: 'bool',
    defaultValue: 0,
    label: 'Allow erase / no history',
    icon: 'delete_sweep',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'sendOnEnter',
    type: 'bool',
    defaultValue: 1,
    label: 'Send on enter',
    icon: 'keyboard_return',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'sendTyping',
    type: 'bool',
    defaultValue: 1,
    label: 'Send typing notifications',
    icon: 'keyboard',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'hideStateEvents',
    type: 'bool',
    defaultValue: 0,
    label: 'Hide unimportant state events',
    icon: 'visibility_off',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'hideMyAvatar',
    type: 'bool',
    defaultValue: 0,
    label: 'Hide my profile picture',
    icon: 'account_box',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'hapticFeedback',
    type: 'bool',
    defaultValue: 1,
    label: 'Haptic feedback',
    icon: 'vibration',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'hideAccountEvents',
    type: 'bool',
    defaultValue: 0,
    label: 'Hide account events',
    icon: 'visibility_off',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'discordTimestamps',
    type: 'bool',
    defaultValue: 0,
    label: 'Discord-style timestamps',
    icon: 'schedule',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'storiesEnabled',
    type: 'bool',
    defaultValue: 1,
    label: 'Stories',
    icon: 'auto_stories',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'showTimestamps',
    type: 'bool',
    defaultValue: 1,
    label: 'Always show timestamps',
    icon: 'schedule',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'showOnlineStatusInChatList',
    type: 'bool',
    defaultValue: 1,
    label: 'Show online status in chat list',
    icon: 'circle',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'doubleTapToEdit',
    type: 'bool',
    defaultValue: 0,
    label: 'Double-tap to edit instead of react',
    icon: 'edit',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'autoAcceptInvites',
    type: 'bool',
    defaultValue: 0,
    label: 'Automatically accept room invitations',
    icon: 'how_to_reg',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'autoArchiveInactiveDays',
    type: 'double',
    defaultValue: 0,
    min: 0,
    max: 180,
    divisions: 6,
    label: 'Archive inactive rooms after days (0 = off)',
    icon: 'history',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'hideRecentsPreview',
    type: 'bool',
    defaultValue: 1,
    label: 'Hide app content in recents',
    icon: 'privacy_tip',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'transparentNavBar',
    type: 'bool',
    defaultValue: 0,
    label: 'Transparent navigation bar (Android)',
    icon: 'palette',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'encryptNewRoomsByDefault',
    type: 'bool',
    defaultValue: 1,
    label: 'Encrypt new direct messages and rooms by default',
    icon: 'lock',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'locationSharingEnabled',
    type: 'bool',
    defaultValue: 1,
    label: 'Location sharing',
    icon: 'location_on',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'notifyReactions',
    type: 'bool',
    defaultValue: 1,
    label: 'Notify on reactions',
    icon: 'emoji_emotions',
    page: 'notifications',
  ),
  BcSettingRow(
    key: 'showContent',
    type: 'bool',
    defaultValue: 1,
    label: 'Show message content',
    icon: 'visibility',
    page: 'notifications',
  ),
  BcSettingRow(
    key: 'badgeCount',
    type: 'bool',
    defaultValue: 1,
    label: 'Badge count',
    icon: 'badge',
    page: 'notifications',
  ),
  BcSettingRow(
    key: 'notifyAvatarChanges',
    type: 'bool',
    defaultValue: 1,
    label: 'Notify on avatar changes',
    icon: 'wallpaper',
    page: 'notifications',
  ),
  BcSettingRow(
    key: 'notifyEdits',
    type: 'bool',
    defaultValue: 1,
    label: 'Notify on message edits',
    icon: 'edit',
    page: 'notifications',
  ),
  BcSettingRow(
    key: 'notifyRedactions',
    type: 'bool',
    defaultValue: 1,
    label: 'Notify on deleted messages',
    icon: 'delete',
    page: 'notifications',
  ),
  BcSettingRow(
    key: 'notifyDirectMessages',
    type: 'bool',
    defaultValue: 1,
    label: 'Notify for direct messages',
    icon: 'person',
    page: 'notifications',
  ),
  BcSettingRow(
    key: 'notifyGroupRooms',
    type: 'bool',
    defaultValue: 1,
    label: 'Notify for group rooms',
    icon: 'forum',
    page: 'notifications',
  ),
  BcSettingRow(
    key: 'notifyFirstUnreadOnly',
    type: 'bool',
    defaultValue: 0,
    label: 'Notify for first unread message only',
    icon: 'mark_email_unread',
    page: 'notifications',
  ),
  BcSettingRow(
    key: 'showUnverifiedDevicesWarning',
    type: 'bool',
    defaultValue: 1,
    label: 'Warn about unverified devices',
    icon: 'verified_user',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'compactUnverifiedDevicesWarning',
    type: 'bool',
    defaultValue: 0,
    label: 'Show unverified devices as a subtle badge',
    icon: 'shield',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'jitsiDomain',
    type: 'string',
    stringDefault: '',
    label: 'Jitsi server domain',
    icon: 'video_call',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'turnServerUrl',
    type: 'string',
    stringDefault: '',
    label: 'TURN server URL (e.g. turn:example.org:3478)',
    icon: 'dns',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'turnServerUsername',
    type: 'string',
    stringDefault: '',
    label: 'TURN server username',
    icon: 'person',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'turnServerCredential',
    type: 'string',
    stringDefault: '',
    label: 'TURN server credential',
    icon: 'key',
    page: 'settings',
  ),
  BcSettingRow(
    key: 'oledMode',
    type: 'bool',
    defaultValue: 0,
    label: 'OLED dark mode',
    icon: 'dark_mode',
    page: 'platform',
  ),
  BcSettingRow(
    key: 'windowTheme',
    type: 'string',
    stringDefault: 'system',
    label: 'Window theme',
    icon: 'palette',
    page: 'platform',
  ),
  BcSettingRow(
    key: 'autoHideTitlebar',
    type: 'bool',
    defaultValue: 0,
    label: 'Auto-hide title bar',
    icon: 'fullscreen',
    page: 'platform',
  ),
  BcSettingRow(
    key: 'reduceAnimations',
    type: 'bool',
    defaultValue: 0,
    label: 'Reduce animations',
    icon: 'motion_photos_off',
    page: 'platform',
  ),
  BcSettingRow(
    key: 'chatBackground',
    type: 'double',
    defaultValue: 0,
    min: 0,
    max: 6,
    label: 'Chat background',
    icon: 'wallpaper',
    page: 'platform',
  ),
];

/// Preference key of every setting in [kSettings] (generated).
abstract final class SettingKeys {
  static const String fontSize = 'fontSize';
  static const String compactMode = 'compactMode';
  static const String autoImages = 'autoImages';
  static const String showCaptions = 'showCaptions';
  static const String linkPreviews = 'linkPreviews';
  static const String previewLines = 'previewLines';
  static const String bubbleRadius = 'bubbleRadius';
  static const String stickerSize = 'stickerSize';
  static const String chatAvatarSize = 'chatAvatarSize';
  static const String roomListSidebar = 'roomListSidebar';
  static const String sidebarWidth = 'sidebarWidth';
  static const String spacesSidebar = 'spacesSidebar';
  static const String spacesSidebarWidth = 'spacesSidebarWidth';
  static const String hideRead = 'hideRead';
  static const String hideLowPrio = 'hideLowPrio';
  static const String publicGroups = 'publicGroups';
  static const String emojiAutocomplete = 'emojiAutocomplete';
  static const String sendReadReceipts = 'sendReadReceipts';
  static const String allowErase = 'allowErase';
  static const String sendOnEnter = 'sendOnEnter';
  static const String sendTyping = 'sendTyping';
  static const String hideStateEvents = 'hideStateEvents';
  static const String hideMyAvatar = 'hideMyAvatar';
  static const String hapticFeedback = 'hapticFeedback';
  static const String hideAccountEvents = 'hideAccountEvents';
  static const String discordTimestamps = 'discordTimestamps';
  static const String storiesEnabled = 'storiesEnabled';
  static const String showTimestamps = 'showTimestamps';
  static const String showOnlineStatusInChatList = 'showOnlineStatusInChatList';
  static const String doubleTapToEdit = 'doubleTapToEdit';
  static const String autoAcceptInvites = 'autoAcceptInvites';
  static const String autoArchiveInactiveDays = 'autoArchiveInactiveDays';
  static const String hideRecentsPreview = 'hideRecentsPreview';
  static const String transparentNavBar = 'transparentNavBar';
  static const String encryptNewRoomsByDefault = 'encryptNewRoomsByDefault';
  static const String locationSharingEnabled = 'locationSharingEnabled';
  static const String notifyReactions = 'notifyReactions';
  static const String showContent = 'showContent';
  static const String badgeCount = 'badgeCount';
  static const String notifyAvatarChanges = 'notifyAvatarChanges';
  static const String notifyEdits = 'notifyEdits';
  static const String notifyRedactions = 'notifyRedactions';
  static const String notifyDirectMessages = 'notifyDirectMessages';
  static const String notifyGroupRooms = 'notifyGroupRooms';
  static const String notifyFirstUnreadOnly = 'notifyFirstUnreadOnly';
  static const String showUnverifiedDevicesWarning =
      'showUnverifiedDevicesWarning';
  static const String compactUnverifiedDevicesWarning =
      'compactUnverifiedDevicesWarning';
  static const String jitsiDomain = 'jitsiDomain';
  static const String turnServerUrl = 'turnServerUrl';
  static const String turnServerUsername = 'turnServerUsername';
  static const String turnServerCredential = 'turnServerCredential';
  static const String oledMode = 'oledMode';
  static const String windowTheme = 'windowTheme';
  static const String autoHideTitlebar = 'autoHideTitlebar';
  static const String reduceAnimations = 'reduceAnimations';
  static const String chatBackground = 'chatBackground';
}

/// Reads a persisted bool setting (generated).
bool bcReadBool(SharedPreferences prefs, String key) =>
    prefs.getBool(key) ??
    (kSettings.firstWhere((s) => s.key == key).defaultValue == 1);

/// Reads a persisted double setting (generated).
double bcReadDouble(SharedPreferences prefs, String key) =>
    prefs.getDouble(key) ??
    kSettings.firstWhere((s) => s.key == key).unchosen.toDouble();

/// Reads a persisted string setting (generated).
String bcReadString(SharedPreferences prefs, String key) =>
    prefs.getString(key) ??
    kSettings.firstWhere((s) => s.key == key).stringDefault;
