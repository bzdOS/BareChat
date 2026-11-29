// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SETTING_LABELS
/// purpose: Map a generated settings row (by key) to its localized label for
///   the settings, notification, media and platform screens.
/// intent: requirements/settings.xml carries English labels only; this table
///   is the single place where a row key meets an L10n string, so a new row
///   without an entry falls back to English instead of crashing.
/// input: l10n: L10n, row: BcSettingRow
/// output: String - localized label, or the English row.label as fallback
/// sideEffects: none
// END_SETTING_LABELS
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/l10n/l10n.dart';

/// The localized label of a generated settings row. The English `label` in
/// requirements/settings.xml stays the fallback for a row with no entry here.
String settingLabel(L10n l10n, BcSettingRow row) {
  switch (row.key) {
    case 'fontSize':
      return l10n.messageFontSize;
    case 'compactMode':
      return l10n.compactModeLabel;
    case 'autoImages':
      return l10n.autoLoadImages;
    case 'showCaptions':
      return l10n.showImageCaptions;
    case 'stickerSize':
      return l10n.stickerSize;
    case 'chatAvatarSize':
      return l10n.settingLabelChatAvatarSize;
    case 'roomListSidebar':
      return l10n.settingLabelRoomListSidebar;
    case 'sidebarWidth':
      return l10n.settingLabelSidebarWidth;
    case 'spacesSidebar':
      return l10n.settingLabelSpacesSidebar;
    case 'spacesSidebarWidth':
      return l10n.settingLabelSpacesSidebarWidth;
    case 'hideRead':
      return l10n.settingLabelHideRead;
    case 'hideLowPrio':
      return l10n.settingLabelHideLowPrio;
    case 'publicGroups':
      return l10n.settingLabelPublicGroups;
    case 'emojiAutocomplete':
      return l10n.settingLabelEmojiAutocomplete;
    case 'sendReadReceipts':
      return l10n.sendReadReceipts;
    case 'allowErase':
      return l10n.settingLabelAllowErase;
    case 'sendOnEnter':
      return l10n.sendOnEnter;
    case 'sendTyping':
      return l10n.sendTypingNotifications;
    case 'hideStateEvents':
      return l10n.settingLabelHideStateEvents;
    case 'hideMyAvatar':
      return l10n.settingLabelHideMyAvatar;
    case 'hapticFeedback':
      return l10n.settingLabelHapticFeedback;
    case 'hideAccountEvents':
      return l10n.settingLabelHideAccountEvents;
    case 'discordTimestamps':
      return l10n.settingLabelDiscordTimestamps;
    case 'storiesEnabled':
      return l10n.settingLabelStoriesEnabled;
    case 'showTimestamps':
      return l10n.settingLabelShowTimestamps;
    case 'showOnlineStatusInChatList':
      return l10n.settingLabelShowOnlineStatusInChatList;
    case 'doubleTapToEdit':
      return l10n.settingLabelDoubleTapToEdit;
    case 'autoAcceptInvites':
      return l10n.settingLabelAutoAcceptInvites;
    case 'hideRecentsPreview':
      return l10n.settingLabelHideRecentsPreview;
    case 'transparentNavBar':
      return l10n.settingLabelTransparentNavBar;
    case 'encryptNewRoomsByDefault':
      return l10n.settingLabelEncryptNewRoomsByDefault;
    case 'locationSharingEnabled':
      return l10n.settingLabelLocationSharingEnabled;
    case 'notifyReactions':
      return l10n.settingLabelNotifyReactions;
    case 'showContent':
      return l10n.settingLabelShowContent;
    case 'badgeCount':
      return l10n.settingLabelBadgeCount;
    case 'notifyAvatarChanges':
      return l10n.settingLabelNotifyAvatarChanges;
    case 'notifyEdits':
      return l10n.settingLabelNotifyEdits;
    case 'notifyRedactions':
      return l10n.settingLabelNotifyRedactions;
    case 'notifyDirectMessages':
      return l10n.settingLabelNotifyDirectMessages;
    case 'notifyGroupRooms':
      return l10n.settingLabelNotifyGroupRooms;
    case 'notifyFirstUnreadOnly':
      return l10n.settingLabelNotifyFirstUnreadOnly;
    case 'pollIntervalSeconds':
      return l10n.settingLabelPollIntervalSeconds;
    case 'showUnverifiedDevicesWarning':
      return l10n.settingLabelShowUnverifiedDevicesWarning;
    case 'compactUnverifiedDevicesWarning':
      return l10n.settingLabelCompactUnverifiedDevicesWarning;
    case 'jitsiDomain':
      return l10n.settingLabelJitsiDomain;
    case 'turnServerUrl':
      return l10n.settingLabelTurnServerUrl;
    case 'turnServerUsername':
      return l10n.settingLabelTurnServerUsername;
    case 'turnServerCredential':
      return l10n.settingLabelTurnServerCredential;
    case 'linkPreviews':
      return l10n.showLinkPreviews;
    case 'previewLines':
      return l10n.messagePreviewLines;
    case 'bubbleRadius':
      return l10n.bubbleRadius;
    case 'oledMode':
      return l10n.oledDarkMode;
    case 'windowTheme':
      return l10n.windowTheme;
    case 'autoHideTitlebar':
      return l10n.autoHideTitleBar;
    case 'reduceAnimations':
      return l10n.reduceAnimationsLabel;
    case 'chatBackground':
      return l10n.chatBackgroundTitle;
    default:
      return row.label;
  }
}
