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
    case SettingKeys.fontSize:
      return l10n.messageFontSize;
    case SettingKeys.compactMode:
      return l10n.compactModeLabel;
    case SettingKeys.autoImages:
      return l10n.autoLoadImages;
    case SettingKeys.showCaptions:
      return l10n.showImageCaptions;
    case SettingKeys.stickerSize:
      return l10n.stickerSize;
    case SettingKeys.chatAvatarSize:
      return l10n.settingLabelChatAvatarSize;
    case SettingKeys.roomListSidebar:
      return l10n.settingLabelRoomListSidebar;
    case SettingKeys.sidebarWidth:
      return l10n.settingLabelSidebarWidth;
    case SettingKeys.spacesSidebar:
      return l10n.settingLabelSpacesSidebar;
    case SettingKeys.spacesSidebarWidth:
      return l10n.settingLabelSpacesSidebarWidth;
    case SettingKeys.hideRead:
      return l10n.settingLabelHideRead;
    case SettingKeys.hideLowPrio:
      return l10n.settingLabelHideLowPrio;
    case SettingKeys.publicGroups:
      return l10n.settingLabelPublicGroups;
    case SettingKeys.emojiAutocomplete:
      return l10n.settingLabelEmojiAutocomplete;
    case SettingKeys.sendReadReceipts:
      return l10n.sendReadReceipts;
    case SettingKeys.allowErase:
      return l10n.settingLabelAllowErase;
    case SettingKeys.sendOnEnter:
      return l10n.sendOnEnter;
    case SettingKeys.sendTyping:
      return l10n.sendTypingNotifications;
    case SettingKeys.hideStateEvents:
      return l10n.settingLabelHideStateEvents;
    case SettingKeys.hideMyAvatar:
      return l10n.settingLabelHideMyAvatar;
    case SettingKeys.hapticFeedback:
      return l10n.settingLabelHapticFeedback;
    case SettingKeys.hideAccountEvents:
      return l10n.settingLabelHideAccountEvents;
    case SettingKeys.discordTimestamps:
      return l10n.settingLabelDiscordTimestamps;
    case SettingKeys.storiesEnabled:
      return l10n.settingLabelStoriesEnabled;
    case SettingKeys.showTimestamps:
      return l10n.settingLabelShowTimestamps;
    case SettingKeys.showOnlineStatusInChatList:
      return l10n.settingLabelShowOnlineStatusInChatList;
    case SettingKeys.doubleTapToEdit:
      return l10n.settingLabelDoubleTapToEdit;
    case SettingKeys.autoAcceptInvites:
      return l10n.settingLabelAutoAcceptInvites;
    case SettingKeys.autoArchiveInactiveDays:
      return l10n.settingLabelAutoArchiveInactiveDays;
    case SettingKeys.hideRecentsPreview:
      return l10n.settingLabelHideRecentsPreview;
    case SettingKeys.transparentNavBar:
      return l10n.settingLabelTransparentNavBar;
    case SettingKeys.encryptNewRoomsByDefault:
      return l10n.settingLabelEncryptNewRoomsByDefault;
    case SettingKeys.locationSharingEnabled:
      return l10n.settingLabelLocationSharingEnabled;
    case SettingKeys.notifyReactions:
      return l10n.settingLabelNotifyReactions;
    case SettingKeys.showContent:
      return l10n.settingLabelShowContent;
    case SettingKeys.badgeCount:
      return l10n.settingLabelBadgeCount;
    case SettingKeys.notifyAvatarChanges:
      return l10n.settingLabelNotifyAvatarChanges;
    case SettingKeys.notifyEdits:
      return l10n.settingLabelNotifyEdits;
    case SettingKeys.notifyRedactions:
      return l10n.settingLabelNotifyRedactions;
    case SettingKeys.notifyDirectMessages:
      return l10n.settingLabelNotifyDirectMessages;
    case SettingKeys.notifyGroupRooms:
      return l10n.settingLabelNotifyGroupRooms;
    case SettingKeys.notifyFirstUnreadOnly:
      return l10n.settingLabelNotifyFirstUnreadOnly;
    case SettingKeys.pollIntervalSeconds:
      return l10n.settingLabelPollIntervalSeconds;
    case SettingKeys.showUnverifiedDevicesWarning:
      return l10n.settingLabelShowUnverifiedDevicesWarning;
    case SettingKeys.compactUnverifiedDevicesWarning:
      return l10n.settingLabelCompactUnverifiedDevicesWarning;
    case SettingKeys.jitsiDomain:
      return l10n.settingLabelJitsiDomain;
    case SettingKeys.turnServerUrl:
      return l10n.settingLabelTurnServerUrl;
    case SettingKeys.turnServerUsername:
      return l10n.settingLabelTurnServerUsername;
    case SettingKeys.turnServerCredential:
      return l10n.settingLabelTurnServerCredential;
    case SettingKeys.linkPreviews:
      return l10n.showLinkPreviews;
    case SettingKeys.previewLines:
      return l10n.messagePreviewLines;
    case SettingKeys.bubbleRadius:
      return l10n.bubbleRadius;
    case SettingKeys.oledMode:
      return l10n.oledDarkMode;
    case SettingKeys.windowTheme:
      return l10n.windowTheme;
    case SettingKeys.autoHideTitlebar:
      return l10n.autoHideTitleBar;
    case SettingKeys.reduceAnimations:
      return l10n.reduceAnimationsLabel;
    case SettingKeys.chatBackground:
      return l10n.chatBackgroundTitle;
    default:
      return row.label;
  }
}
