// GENERATED — do not edit, run python3 scripts/gen_schema.py
//
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:flutter/foundation.dart' show ValueKey;
import 'package:flutter_test/flutter_test.dart';

abstract final class LoginFinders {
  static Finder get homeserver =>
      find.bySemanticsIdentifier(LoginIds.homeserver);
  static Finder get homeserverByKey => find.byKey(LoginKeys.homeserver);
  static Finder get username => find.bySemanticsIdentifier(LoginIds.username);
  static Finder get usernameByKey => find.byKey(LoginKeys.username);
  static Finder get password => find.bySemanticsIdentifier(LoginIds.password);
  static Finder get passwordByKey => find.byKey(LoginKeys.password);
  static Finder get signIn => find.bySemanticsIdentifier(LoginIds.signIn);
  static Finder get signInByKey => find.byKey(LoginKeys.signIn);
  static Finder get forgotPassword =>
      find.bySemanticsIdentifier(LoginIds.forgotPassword);
  static Finder get register => find.bySemanticsIdentifier(LoginIds.register);
  static Finder get error => find.bySemanticsIdentifier(LoginIds.error);
  static Finder get logo => find.bySemanticsIdentifier(LoginIds.logo);
  static Finder get logoByKey => find.byKey(LoginKeys.logo);
  static Finder get addAccountClose =>
      find.bySemanticsIdentifier(LoginIds.addAccountClose);
  static Finder get addAccountCloseByKey =>
      find.byKey(LoginKeys.addAccountClose);
  static Finder get continueWithoutAccount =>
      find.bySemanticsIdentifier(LoginIds.continueWithoutAccount);
  static Finder get continueWithoutAccountByKey =>
      find.byKey(LoginKeys.continueWithoutAccount);
  static Finder get addAccountNote =>
      find.bySemanticsIdentifier(LoginIds.addAccountNote);
  static Finder get addAccountNoteByKey => find.byKey(LoginKeys.addAccountNote);
  static Finder get signInFocusRing =>
      find.bySemanticsIdentifier(LoginIds.signInFocusRing);
  static Finder get signInFocusRingByKey =>
      find.byKey(LoginKeys.signInFocusRing);
  static Finder get connectionNote =>
      find.bySemanticsIdentifier(LoginIds.connectionNote);
  static Finder get connectionNoteByKey => find.byKey(LoginKeys.connectionNote);
  static Finder get connectionWarning =>
      find.bySemanticsIdentifier(LoginIds.connectionWarning);
  static Finder get connectionWarningByKey =>
      find.byKey(LoginKeys.connectionWarning);
  static Finder get wideForm => find.bySemanticsIdentifier(LoginIds.wideForm);
  static Finder get wideFormByKey => find.byKey(LoginKeys.wideForm);
}

abstract final class UserSettingsFinders {
  static Finder get switchAccount =>
      find.bySemanticsIdentifier(UserSettingsIds.switchAccount);
  static Finder get loadingProfile =>
      find.bySemanticsIdentifier(UserSettingsIds.loadingProfile);
  static Finder get loadingProfileByKey =>
      find.byKey(UserSettingsKeys.loadingProfile);
  static Finder get serverUnavailable =>
      find.bySemanticsIdentifier(UserSettingsIds.serverUnavailable);
  static Finder get serverUnavailableByKey =>
      find.byKey(UserSettingsKeys.serverUnavailable);
  static Finder get customFieldsTimedOut =>
      find.bySemanticsIdentifier(UserSettingsIds.customFieldsTimedOut);
  static Finder get customFieldsTimedOutByKey =>
      find.byKey(UserSettingsKeys.customFieldsTimedOut);
  static Finder get dangerZone =>
      find.bySemanticsIdentifier(UserSettingsIds.dangerZone);
  static Finder get dangerZoneByKey => find.byKey(UserSettingsKeys.dangerZone);
  static Finder get appSettings =>
      find.bySemanticsIdentifier(UserSettingsIds.appSettings);
  static Finder get appSettingsByKey =>
      find.byKey(UserSettingsKeys.appSettings);
  static Finder get whatsNew =>
      find.bySemanticsIdentifier(UserSettingsIds.whatsNew);
  static Finder get exportSession =>
      find.bySemanticsIdentifier(UserSettingsIds.exportSession);
  static Finder get exportSessionByKey =>
      find.byKey(UserSettingsKeys.exportSession);
  static Finder get exportExplanation =>
      find.bySemanticsIdentifier(UserSettingsIds.exportExplanation);
  static Finder get exportExplanationByKey =>
      find.byKey(UserSettingsKeys.exportExplanation);
  static Finder get exportError =>
      find.bySemanticsIdentifier(UserSettingsIds.exportError);
  static Finder get exportErrorByKey =>
      find.byKey(UserSettingsKeys.exportError);
  static Finder get exportSubmit =>
      find.bySemanticsIdentifier(UserSettingsIds.exportSubmit);
  static Finder get exportSubmitByKey =>
      find.byKey(UserSettingsKeys.exportSubmit);
}

abstract final class ChatlistFinders {
  static Finder get roomTooltip =>
      find.bySemanticsIdentifier(ChatlistIds.roomTooltip);
  static Finder roomTooltipByKey(String roomId) =>
      find.byKey(ChatlistKeys.roomTooltip(roomId));
  static Finder get bcChatListItemHighlightContainer =>
      find.bySemanticsIdentifier(ChatlistIds.bcChatListItemHighlightContainer);
  static Finder get bcChatListItemHighlightContainerByKey =>
      find.byKey(ChatlistKeys.bcChatListItemHighlightContainer);
  static Finder get chatListItemDisambiguator =>
      find.bySemanticsIdentifier(ChatlistIds.chatListItemDisambiguator);
  static Finder get chatListItemDisambiguatorByKey =>
      find.byKey(ChatlistKeys.chatListItemDisambiguator);
  static Finder get moreFilters =>
      find.bySemanticsIdentifier(ChatlistIds.moreFilters);
  static Finder get moreFiltersByKey => find.byKey(ChatlistKeys.moreFilters);
  static Finder get favouritesSectionHeader =>
      find.bySemanticsIdentifier(ChatlistIds.favouritesSectionHeader);
  static Finder get favouritesSectionHeaderByKey =>
      find.byKey(ChatlistKeys.favouritesSectionHeader);
  static Finder get inactiveSectionHeader =>
      find.bySemanticsIdentifier(ChatlistIds.inactiveSectionHeader);
  static Finder get inactiveSectionHeaderByKey =>
      find.byKey(ChatlistKeys.inactiveSectionHeader);
  static Finder get popupRoomOptions =>
      find.bySemanticsIdentifier(ChatlistIds.popupRoomOptions);
  static Finder get popupRoomOptionsByKey =>
      find.byKey(ChatlistKeys.popupRoomOptions);
  static Finder get menuJoinRoom =>
      find.bySemanticsIdentifier(ChatlistIds.menuJoinRoom);
  static Finder get menuJoinRoomByKey => find.byKey(ChatlistKeys.menuJoinRoom);
  static Finder get menuNewDm =>
      find.bySemanticsIdentifier(ChatlistIds.menuNewDm);
  static Finder get menuNewDmByKey => find.byKey(ChatlistKeys.menuNewDm);
  static Finder get menuNewGroup =>
      find.bySemanticsIdentifier(ChatlistIds.menuNewGroup);
  static Finder get menuNewGroupByKey => find.byKey(ChatlistKeys.menuNewGroup);
  static Finder get menuNewSpace =>
      find.bySemanticsIdentifier(ChatlistIds.menuNewSpace);
  static Finder get menuNewSpaceByKey => find.byKey(ChatlistKeys.menuNewSpace);
  static Finder get menuHideEmpty =>
      find.bySemanticsIdentifier(ChatlistIds.menuHideEmpty);
  static Finder get menuHideEmptyByKey =>
      find.byKey(ChatlistKeys.menuHideEmpty);
  static Finder get menuManualOrder =>
      find.bySemanticsIdentifier(ChatlistIds.menuManualOrder);
  static Finder get menuManualOrderByKey =>
      find.byKey(ChatlistKeys.menuManualOrder);
  static Finder get roomPreview =>
      find.bySemanticsIdentifier(ChatlistIds.roomPreview);
  static Finder get roomPreviewByKey => find.byKey(ChatlistKeys.roomPreview);
  static Finder get roomName =>
      find.bySemanticsIdentifier(ChatlistIds.roomName);
  static Finder get roomNameByKey => find.byKey(ChatlistKeys.roomName);
  static Finder get roomRow => find.bySemanticsIdentifier(ChatlistIds.roomRow);
  static Finder get menuLogout =>
      find.bySemanticsIdentifier(ChatlistIds.menuLogout);
  static Finder get menuLogoutByKey => find.byKey(ChatlistKeys.menuLogout);
  static Finder get menuLogoutDevices =>
      find.bySemanticsIdentifier(ChatlistIds.menuLogoutDevices);
  static Finder get menuLogoutDevicesByKey =>
      find.byKey(ChatlistKeys.menuLogoutDevices);
  static Finder get syncStatus =>
      find.bySemanticsIdentifier(ChatlistIds.syncStatus);
  static Finder get searchField =>
      find.bySemanticsIdentifier(ChatlistIds.searchField);
  static Finder get searchFieldByKey => find.byKey(ChatlistKeys.searchField);
  static Finder get searchSummary =>
      find.bySemanticsIdentifier(ChatlistIds.searchSummary);
  static Finder get searchSummaryByKey =>
      find.byKey(ChatlistKeys.searchSummary);
}

abstract final class SettingsNavFinders {
  static Finder get section =>
      find.bySemanticsIdentifier(SettingsNavIds.section);
}

abstract final class AppSettingsFinders {
  static Finder get agentSettingsTile =>
      find.bySemanticsIdentifier(AppSettingsIds.agentSettingsTile);
  static Finder get agentSettingsTileByKey =>
      find.byKey(AppSettingsKeys.agentSettingsTile);
  static Finder get agentMcpTile =>
      find.bySemanticsIdentifier(AppSettingsIds.agentMcpTile);
  static Finder get agentMcpTileByKey =>
      find.byKey(AppSettingsKeys.agentMcpTile);
  static Finder get back => find.bySemanticsIdentifier(AppSettingsIds.back);
  static Finder get clearRecentEmoji =>
      find.bySemanticsIdentifier(AppSettingsIds.clearRecentEmoji);
  static Finder get clearRecentStickers =>
      find.bySemanticsIdentifier(AppSettingsIds.clearRecentStickers);
  static Finder get about => find.bySemanticsIdentifier(AppSettingsIds.about);
  static Finder get sourceCode =>
      find.bySemanticsIdentifier(AppSettingsIds.sourceCode);
  static Finder get bugReport =>
      find.bySemanticsIdentifier(AppSettingsIds.bugReport);
  static Finder get website =>
      find.bySemanticsIdentifier(AppSettingsIds.website);
  static Finder get stringRow =>
      find.bySemanticsIdentifier(AppSettingsIds.stringRow);
  static Finder get editStringField =>
      find.bySemanticsIdentifier(AppSettingsIds.editStringField);
  static Finder get editCancel =>
      find.bySemanticsIdentifier(AppSettingsIds.editCancel);
  static Finder get editSave =>
      find.bySemanticsIdentifier(AppSettingsIds.editSave);
}

abstract final class MediaSettingsFinders {
  static Finder get mediaArchiveTile =>
      find.bySemanticsIdentifier(MediaSettingsIds.mediaArchiveTile);
  static Finder get mediaArchiveTileByKey =>
      find.byKey(MediaSettingsKeys.mediaArchiveTile);
  static Finder get mediaArchiveDelete =>
      find.bySemanticsIdentifier(MediaSettingsIds.mediaArchiveDelete);
  static Finder get mediaArchiveDeleteByKey =>
      find.byKey(MediaSettingsKeys.mediaArchiveDelete);
  static Finder get autoLoadImages =>
      find.bySemanticsIdentifier(MediaSettingsIds.autoLoadImages);
  static Finder get linkPreviews =>
      find.bySemanticsIdentifier(MediaSettingsIds.linkPreviews);
  static Finder get showCaptions =>
      find.bySemanticsIdentifier(MediaSettingsIds.showCaptions);
  static Finder get clearMediaCache =>
      find.bySemanticsIdentifier(MediaSettingsIds.clearMediaCache);
  static Finder get deleteDialogCancel =>
      find.bySemanticsIdentifier(MediaSettingsIds.deleteDialogCancel);
  static Finder get deleteDialogConfirm =>
      find.bySemanticsIdentifier(MediaSettingsIds.deleteDialogConfirm);
  static Finder get fontSizeSlider =>
      find.bySemanticsIdentifier(MediaSettingsIds.fontSizeSlider);
  static Finder get stickerSizeSlider =>
      find.bySemanticsIdentifier(MediaSettingsIds.stickerSizeSlider);
  static Finder get previewLinesSlider =>
      find.bySemanticsIdentifier(MediaSettingsIds.previewLinesSlider);
  static Finder get bubbleRadiusSlider =>
      find.bySemanticsIdentifier(MediaSettingsIds.bubbleRadiusSlider);
}

abstract final class RoomSettingsFinders {
  static Finder get autoSaveMedia =>
      find.bySemanticsIdentifier(RoomSettingsIds.autoSaveMedia);
  static Finder get autoSaveMediaByKey =>
      find.byKey(RoomSettingsKeys.autoSaveMedia);
  static Finder get back => find.bySemanticsIdentifier(RoomSettingsIds.back);
  static Finder get changeAvatar =>
      find.bySemanticsIdentifier(RoomSettingsIds.changeAvatar);
  static Finder get memberSearch =>
      find.bySemanticsIdentifier(RoomSettingsIds.memberSearch);
  static Finder get inviteMember =>
      find.bySemanticsIdentifier(RoomSettingsIds.inviteMember);
  static Finder get isDirect =>
      find.bySemanticsIdentifier(RoomSettingsIds.isDirect);
  static Finder get mentionsOnly =>
      find.bySemanticsIdentifier(RoomSettingsIds.mentionsOnly);
  static Finder get muted => find.bySemanticsIdentifier(RoomSettingsIds.muted);
  static Finder get enableEncryption =>
      find.bySemanticsIdentifier(RoomSettingsIds.enableEncryption);
  static Finder get resetEncryptionKeys =>
      find.bySemanticsIdentifier(RoomSettingsIds.resetEncryptionKeys);
  static Finder get clearLocalCache =>
      find.bySemanticsIdentifier(RoomSettingsIds.clearLocalCache);
  static Finder get clearAllMessages =>
      find.bySemanticsIdentifier(RoomSettingsIds.clearAllMessages);
  static Finder get leaveRoom =>
      find.bySemanticsIdentifier(RoomSettingsIds.leaveRoom);
  static Finder get forgetRoom =>
      find.bySemanticsIdentifier(RoomSettingsIds.forgetRoom);
  static Finder get confirmField =>
      find.bySemanticsIdentifier(RoomSettingsIds.confirmField);
  static Finder get confirmCancel =>
      find.bySemanticsIdentifier(RoomSettingsIds.confirmCancel);
  static Finder get confirmClear =>
      find.bySemanticsIdentifier(RoomSettingsIds.confirmClear);
  static Finder get nameField =>
      find.bySemanticsIdentifier(RoomSettingsIds.nameField);
  static Finder get topicField =>
      find.bySemanticsIdentifier(RoomSettingsIds.topicField);
  static Finder get copyRoomName =>
      find.bySemanticsIdentifier(RoomSettingsIds.copyRoomName);
  static Finder get copyRoomId =>
      find.bySemanticsIdentifier(RoomSettingsIds.copyRoomId);
  static Finder get copyTopic =>
      find.bySemanticsIdentifier(RoomSettingsIds.copyTopic);
  static Finder get saveNameTopic =>
      find.bySemanticsIdentifier(RoomSettingsIds.saveNameTopic);
  static Finder get aclAdd =>
      find.bySemanticsIdentifier(RoomSettingsIds.aclAdd);
}

abstract final class ChatFinders {
  static Finder get roomUnavailable =>
      find.bySemanticsIdentifier(ChatIds.roomUnavailable);
  static Finder get chatBack => find.bySemanticsIdentifier(ChatIds.chatBack);
  static Finder get chatBackByKey => find.byKey(ChatKeys.chatBack);
  static Finder get encryptionStrip =>
      find.bySemanticsIdentifier(ChatIds.encryptionStrip);
  static Finder get encryptionStripByKey =>
      find.byKey(ChatKeys.encryptionStrip);
  static Finder get checkKeys => find.bySemanticsIdentifier(ChatIds.checkKeys);
  static Finder get checkKeysByKey => find.byKey(ChatKeys.checkKeys);
  static Finder get messageList =>
      find.bySemanticsIdentifier(ChatIds.messageList);
  static Finder get stickyDay => find.bySemanticsIdentifier(ChatIds.stickyDay);
  static Finder get messageBubble =>
      find.bySemanticsIdentifier(ChatIds.messageBubble);
  static Finder get serviceLine =>
      find.bySemanticsIdentifier(ChatIds.serviceLine);
  static Finder get encryptionDivider =>
      find.bySemanticsIdentifier(ChatIds.encryptionDivider);
  static Finder get unencryptedMark =>
      find.bySemanticsIdentifier(ChatIds.unencryptedMark);
  static Finder get quickReaction =>
      find.bySemanticsIdentifier(ChatIds.quickReaction);
  static Finder get hoverReply =>
      find.bySemanticsIdentifier(ChatIds.hoverReply);
  static Finder get hoverSelect =>
      find.bySemanticsIdentifier(ChatIds.hoverSelect);
  static Finder get reactionChip =>
      find.bySemanticsIdentifier(ChatIds.reactionChip);
  static Finder get messageRetry =>
      find.bySemanticsIdentifier(ChatIds.messageRetry);
  static Finder get messageRetryWords =>
      find.bySemanticsIdentifier(ChatIds.messageRetryWords);
  static Finder get messageRetryWordsByKey =>
      find.byKey(ChatKeys.messageRetryWords);
  static Finder get urlPreviewStack =>
      find.bySemanticsIdentifier(ChatIds.urlPreviewStack);
  static Finder urlPreviewStackByKey(String url) =>
      find.byKey(ChatKeys.urlPreviewStack(url));
  static Finder get xEditVersion =>
      find.bySemanticsIdentifier(ChatIds.xEditVersion);
  static Finder xEditVersionByKey(int index) =>
      find.byKey(ChatKeys.xEditVersion(index));
  static Finder get bcTimestampText =>
      find.bySemanticsIdentifier(ChatIds.bcTimestampText);
  static Finder get bcTimestampTextByKey =>
      find.byKey(ChatKeys.bcTimestampText);
  static Finder get chatHeaderRoomName =>
      find.bySemanticsIdentifier(ChatIds.chatHeaderRoomName);
  static Finder get chatHeaderRoomNameByKey =>
      find.byKey(ChatKeys.chatHeaderRoomName);
  static Finder get chatHeaderSubtitle =>
      find.bySemanticsIdentifier(ChatIds.chatHeaderSubtitle);
  static Finder get chatHeaderSubtitleByKey =>
      find.byKey(ChatKeys.chatHeaderSubtitle);
  static Finder get chatComposerAttachFile =>
      find.bySemanticsIdentifier(ChatIds.chatComposerAttachFile);
  static Finder get chatComposerAttachFileByKey =>
      find.byKey(ChatKeys.chatComposerAttachFile);
  static Finder get attachSheetCamera =>
      find.bySemanticsIdentifier(ChatIds.attachSheetCamera);
  static Finder get attachSheetCameraByKey =>
      find.byKey(ChatKeys.attachSheetCamera);
  static Finder get attachSheetPhotos =>
      find.bySemanticsIdentifier(ChatIds.attachSheetPhotos);
  static Finder get attachSheetPhotosByKey =>
      find.byKey(ChatKeys.attachSheetPhotos);
  static Finder get attachSheetFiles =>
      find.bySemanticsIdentifier(ChatIds.attachSheetFiles);
  static Finder get attachSheetFilesByKey =>
      find.byKey(ChatKeys.attachSheetFiles);
  static Finder get attachSheetLocation =>
      find.bySemanticsIdentifier(ChatIds.attachSheetLocation);
  static Finder get attachSheetLocationByKey =>
      find.byKey(ChatKeys.attachSheetLocation);
  static Finder get attachSheetLiveLocation =>
      find.bySemanticsIdentifier(ChatIds.attachSheetLiveLocation);
  static Finder get attachSheetLiveLocationByKey =>
      find.byKey(ChatKeys.attachSheetLiveLocation);
  static Finder get attachSheetGif =>
      find.bySemanticsIdentifier(ChatIds.attachSheetGif);
  static Finder get attachSheetGifByKey => find.byKey(ChatKeys.attachSheetGif);
  static Finder get attachSheetScheduleSend =>
      find.bySemanticsIdentifier(ChatIds.attachSheetScheduleSend);
  static Finder get attachSheetScheduleSendByKey =>
      find.byKey(ChatKeys.attachSheetScheduleSend);
  static Finder get recentFilesBrowse =>
      find.bySemanticsIdentifier(ChatIds.recentFilesBrowse);
  static Finder get recentFilesBrowseByKey =>
      find.byKey(ChatKeys.recentFilesBrowse);
  static Finder get recentFilesItem =>
      find.bySemanticsIdentifier(ChatIds.recentFilesItem);
  static Finder recentFilesItemByKey(int index) =>
      find.byKey(ChatKeys.recentFilesItem(index));
  static Finder get chatComposerEmojiEntry =>
      find.bySemanticsIdentifier(ChatIds.chatComposerEmojiEntry);
  static Finder get chatComposerEmojiEntryByKey =>
      find.byKey(ChatKeys.chatComposerEmojiEntry);
  static Finder get chatComposerFormatting =>
      find.bySemanticsIdentifier(ChatIds.chatComposerFormatting);
  static Finder get composerSelfDestruct =>
      find.bySemanticsIdentifier(ChatIds.composerSelfDestruct);
  static Finder get selfDestructOff =>
      find.bySemanticsIdentifier(ChatIds.selfDestructOff);
  static Finder get attachmentEdit =>
      find.bySemanticsIdentifier(ChatIds.attachmentEdit);
  static Finder get attachmentRemove =>
      find.bySemanticsIdentifier(ChatIds.attachmentRemove);
  static Finder get replyCancel =>
      find.bySemanticsIdentifier(ChatIds.replyCancel);
  static Finder get chatComposerField =>
      find.bySemanticsIdentifier(ChatIds.chatComposerField);
  static Finder get chatComposerFieldByKey =>
      find.byKey(ChatKeys.chatComposerField);
  static Finder get chatComposerEmojiStickers =>
      find.bySemanticsIdentifier(ChatIds.chatComposerEmojiStickers);
  static Finder get chatComposerStickerEntry =>
      find.bySemanticsIdentifier(ChatIds.chatComposerStickerEntry);
  static Finder get chatComposerStickerEntryByKey =>
      find.byKey(ChatKeys.chatComposerStickerEntry);
  static Finder get chatSendButton =>
      find.bySemanticsIdentifier(ChatIds.chatSendButton);
  static Finder get chatSendButtonByKey => find.byKey(ChatKeys.chatSendButton);
  static Finder get removeMetadataToggle =>
      find.bySemanticsIdentifier(ChatIds.removeMetadataToggle);
  static Finder get removeMetadataToggleByKey =>
      find.byKey(ChatKeys.removeMetadataToggle);
  static Finder get timelineBox =>
      find.bySemanticsIdentifier(ChatIds.timelineBox);
  static Finder get timelineBoxByKey => find.byKey(ChatKeys.timelineBox);
  static Finder get xEditHistoryDialog =>
      find.bySemanticsIdentifier(ChatIds.xEditHistoryDialog);
  static Finder get xEditHistoryDialogByKey =>
      find.byKey(ChatKeys.xEditHistoryDialog);
  static Finder get xEditHistoryOpen =>
      find.bySemanticsIdentifier(ChatIds.xEditHistoryOpen);
  static Finder get xEditHistoryOpenByKey =>
      find.byKey(ChatKeys.xEditHistoryOpen);
  static Finder get chatMenuEdit =>
      find.bySemanticsIdentifier(ChatIds.chatMenuEdit);
  static Finder get chatMenuEditByKey => find.byKey(ChatKeys.chatMenuEdit);
  static Finder get chatMenuDelete =>
      find.bySemanticsIdentifier(ChatIds.chatMenuDelete);
  static Finder get chatMenuDeleteByKey => find.byKey(ChatKeys.chatMenuDelete);
  static Finder get chatMenuReport =>
      find.bySemanticsIdentifier(ChatIds.chatMenuReport);
  static Finder get chatMenuReportByKey => find.byKey(ChatKeys.chatMenuReport);
  static Finder get chatDeleteConfirm =>
      find.bySemanticsIdentifier(ChatIds.chatDeleteConfirm);
  static Finder get chatDeleteConfirmByKey =>
      find.byKey(ChatKeys.chatDeleteConfirm);
  static Finder get xTickDeleted =>
      find.bySemanticsIdentifier(ChatIds.xTickDeleted);
  static Finder get xTickDeletedByKey => find.byKey(ChatKeys.xTickDeleted);
  static Finder get xTickDelivered =>
      find.bySemanticsIdentifier(ChatIds.xTickDelivered);
  static Finder get xTickDeliveredByKey => find.byKey(ChatKeys.xTickDelivered);
  static Finder get xTickRead => find.bySemanticsIdentifier(ChatIds.xTickRead);
  static Finder get xTickReadByKey => find.byKey(ChatKeys.xTickRead);
  static Finder get xTickSent => find.bySemanticsIdentifier(ChatIds.xTickSent);
  static Finder get xTickSentByKey => find.byKey(ChatKeys.xTickSent);
  static Finder get cancelUpload =>
      find.bySemanticsIdentifier(ChatIds.cancelUpload);
  static Finder get cancelUploadByKey => find.byKey(ChatKeys.cancelUpload);
  static Finder get uploadingIndicator =>
      find.bySemanticsIdentifier(ChatIds.uploadingIndicator);
  static Finder get uploadingIndicatorByKey =>
      find.byKey(ChatKeys.uploadingIndicator);
  static Finder get preparingFiles =>
      find.bySemanticsIdentifier(ChatIds.preparingFiles);
  static Finder get preparingFilesByKey => find.byKey(ChatKeys.preparingFiles);
  static Finder get cancelPreparingFiles =>
      find.bySemanticsIdentifier(ChatIds.cancelPreparingFiles);
  static Finder get cancelPreparingFilesByKey =>
      find.byKey(ChatKeys.cancelPreparingFiles);
  static Finder get videoNoteBubble =>
      find.bySemanticsIdentifier(ChatIds.videoNoteBubble);
  static Finder get videoNoteBubbleByKey =>
      find.byKey(ChatKeys.videoNoteBubble);
  static Finder get attachVideoNote =>
      find.bySemanticsIdentifier(ChatIds.attachVideoNote);
  static Finder get attachVideoNoteByKey =>
      find.byKey(ChatKeys.attachVideoNote);
  static Finder get scheduledBanner =>
      find.bySemanticsIdentifier(ChatIds.scheduledBanner);
  static Finder get scheduledBannerByKey =>
      find.byKey(ChatKeys.scheduledBanner);
  static Finder get scheduledManage =>
      find.bySemanticsIdentifier(ChatIds.scheduledManage);
  static Finder get scheduledManageByKey =>
      find.byKey(ChatKeys.scheduledManage);
  static Finder get scheduledList =>
      find.bySemanticsIdentifier(ChatIds.scheduledList);
  static Finder get scheduledListByKey => find.byKey(ChatKeys.scheduledList);
  static Finder get scheduledRow =>
      find.bySemanticsIdentifier(ChatIds.scheduledRow);
  static Finder scheduledRowByKey(String id) =>
      find.byKey(ChatKeys.scheduledRow(id));
  static Finder get scheduledCancel =>
      find.bySemanticsIdentifier(ChatIds.scheduledCancel);
  static Finder scheduledCancelByKey(String id) =>
      find.byKey(ChatKeys.scheduledCancel(id));
  static Finder get scheduledUnavailable =>
      find.bySemanticsIdentifier(ChatIds.scheduledUnavailable);
  static Finder scheduledUnavailableByKey(String account) =>
      find.byKey(ChatKeys.scheduledUnavailable(account));
  static Finder get scheduledEmpty =>
      find.bySemanticsIdentifier(ChatIds.scheduledEmpty);
  static Finder get scheduledEmptyByKey => find.byKey(ChatKeys.scheduledEmpty);
  static Finder get roomOptions =>
      find.bySemanticsIdentifier(ChatIds.roomOptions);
  static Finder get roomOptionsByKey => find.byKey(ChatKeys.roomOptions);
  static Finder get menuRoomSettings =>
      find.bySemanticsIdentifier(ChatIds.menuRoomSettings);
  static Finder get menuRoomSettingsByKey =>
      find.byKey(ChatKeys.menuRoomSettings);
}

abstract final class StickerManagerFinders {
  static Finder get importPack =>
      find.bySemanticsIdentifier(StickerManagerIds.importPack);
  static Finder get importPhotos =>
      find.bySemanticsIdentifier(StickerManagerIds.importPhotos);
  static Finder get stickerTile =>
      find.bySemanticsIdentifier(StickerManagerIds.stickerTile);
}

abstract final class StartupErrorFinders {
  static Finder get title => find.bySemanticsIdentifier(StartupErrorIds.title);
  static Finder get titleByKey => find.byKey(StartupErrorKeys.title);
  static Finder get details =>
      find.bySemanticsIdentifier(StartupErrorIds.details);
  static Finder get detailsByKey => find.byKey(StartupErrorKeys.details);
  static Finder get retry => find.bySemanticsIdentifier(StartupErrorIds.retry);
  static Finder get retryByKey => find.byKey(StartupErrorKeys.retry);
  static Finder get reset => find.bySemanticsIdentifier(StartupErrorIds.reset);
  static Finder get resetByKey => find.byKey(StartupErrorKeys.reset);
  static Finder get resetUnsent =>
      find.bySemanticsIdentifier(StartupErrorIds.resetUnsent);
}

abstract final class DialogFinders {
  static Finder get confirm => find.bySemanticsIdentifier(DialogIds.confirm);
  static Finder get linkAnswer =>
      find.bySemanticsIdentifier(DialogIds.linkAnswer);
  static Finder get linkUserMessage =>
      find.bySemanticsIdentifier(DialogIds.linkUserMessage);
  static Finder get signingOut =>
      find.bySemanticsIdentifier(DialogIds.signingOut);
  static Finder get cancel => find.bySemanticsIdentifier(DialogIds.cancel);
  static Finder get close => find.bySemanticsIdentifier(DialogIds.close);
  static Finder get recoveryClose =>
      find.bySemanticsIdentifier(DialogIds.recoveryClose);
  static Finder get secretCopy =>
      find.bySemanticsIdentifier(DialogIds.secretCopy);
  static Finder get newGroupEncryptSwitch =>
      find.bySemanticsIdentifier(DialogIds.newGroupEncryptSwitch);
  static Finder get newGroupEncryptSwitchByKey =>
      find.byKey(DialogKeys.newGroupEncryptSwitch);
  static Finder get reportReasonField =>
      find.bySemanticsIdentifier(DialogIds.reportReasonField);
  static Finder get reportConfirm =>
      find.bySemanticsIdentifier(DialogIds.reportConfirm);
  static Finder get reportConfirmByKey => find.byKey(DialogKeys.reportConfirm);
}

abstract final class MemberListFinders {
  static Finder get memberRow =>
      find.bySemanticsIdentifier(MemberListIds.memberRow);
  static Finder get ignoreUser =>
      find.bySemanticsIdentifier(MemberListIds.ignoreUser);
  static Finder get ignoreUserByKey => find.byKey(MemberListKeys.ignoreUser);
  static Finder get unignoreUser =>
      find.bySemanticsIdentifier(MemberListIds.unignoreUser);
  static Finder get unignoreUserByKey =>
      find.byKey(MemberListKeys.unignoreUser);
  static Finder get setNickname =>
      find.bySemanticsIdentifier(MemberListIds.setNickname);
  static Finder get removeMember =>
      find.bySemanticsIdentifier(MemberListIds.removeMember);
  static Finder get unbanMember =>
      find.bySemanticsIdentifier(MemberListIds.unbanMember);
}

abstract final class WhatsNewFinders {
  static Finder get notes => find.bySemanticsIdentifier(WhatsNewIds.notes);
  static Finder get note => find.bySemanticsIdentifier(WhatsNewIds.note);
  static Finder get close => find.bySemanticsIdentifier(WhatsNewIds.close);
}

abstract final class StoryViewerFinders {
  static Finder get storyMedia =>
      find.bySemanticsIdentifier(StoryViewerIds.storyMedia);
  static Finder storyMediaByKey(String eventId) =>
      find.byKey(StoryViewerKeys.storyMedia(eventId));
  static Finder get storyHeader =>
      find.bySemanticsIdentifier(StoryViewerIds.storyHeader);
  static Finder get storyHeaderByKey => find.byKey(StoryViewerKeys.storyHeader);
  static Finder get storyProgressBar =>
      find.bySemanticsIdentifier(StoryViewerIds.storyProgressBar);
  static Finder get storyProgressBarByKey =>
      find.byKey(StoryViewerKeys.storyProgressBar);
  static Finder get storyDeleteButton =>
      find.bySemanticsIdentifier(StoryViewerIds.storyDeleteButton);
  static Finder get storyDeleteButtonByKey =>
      find.byKey(StoryViewerKeys.storyDeleteButton);
  static Finder get storyOverlayText =>
      find.bySemanticsIdentifier(StoryViewerIds.storyOverlayText);
  static Finder get storyOverlayTextByKey =>
      find.byKey(StoryViewerKeys.storyOverlayText);
}

abstract final class StoriesBarFinders {
  static Finder get storyAvatar =>
      find.bySemanticsIdentifier(StoriesBarIds.storyAvatar);
  static Finder storyAvatarByKey(String roomId) =>
      find.byKey(StoriesBarKeys.storyAvatar(roomId));
  static Finder get storyRing =>
      find.bySemanticsIdentifier(StoriesBarIds.storyRing);
  static Finder get storyRingByKey => find.byKey(StoriesBarKeys.storyRing);
  static Finder get addStorySlot =>
      find.bySemanticsIdentifier(StoriesBarIds.addStorySlot);
  static Finder get addStorySlotByKey =>
      find.byKey(StoriesBarKeys.addStorySlot);
}

abstract final class UrlPreviewFinders {
  static Finder get preview =>
      find.bySemanticsIdentifier(UrlPreviewIds.preview);
  static Finder previewByKey(String url) =>
      find.byKey(UrlPreviewKeys.preview(url));
}

abstract final class SpacesSidebarFinders {
  static Finder get row => find.bySemanticsIdentifier(SpacesSidebarIds.row);
  static Finder rowByKey(String roomId) =>
      find.byKey(SpacesSidebarKeys.row(roomId));
  static Finder get toggle =>
      find.bySemanticsIdentifier(SpacesSidebarIds.toggle);
  static Finder toggleByKey(String roomId) =>
      find.byKey(SpacesSidebarKeys.toggle(roomId));
  static Finder get railResizeHandle =>
      find.bySemanticsIdentifier(SpacesSidebarIds.railResizeHandle);
  static Finder get railResizeHandleByKey =>
      find.byKey(SpacesSidebarKeys.railResizeHandle);
  static Finder get railCollapseButton =>
      find.bySemanticsIdentifier(SpacesSidebarIds.railCollapseButton);
  static Finder get railCollapseButtonByKey =>
      find.byKey(SpacesSidebarKeys.railCollapseButton);
}

abstract final class AppLockFinders {
  static Finder get retryWait =>
      find.bySemanticsIdentifier(AppLockIds.retryWait);
  static Finder get retryWaitByKey => find.byKey(AppLockKeys.retryWait);
  static Finder get deviceConfirm =>
      find.bySemanticsIdentifier(AppLockIds.deviceConfirm);
  static Finder get deviceConfirmByKey => find.byKey(AppLockKeys.deviceConfirm);
}

abstract final class AgentChatFinders {
  static Finder get agentToolRow =>
      find.bySemanticsIdentifier(AgentChatIds.agentToolRow);
  static Finder agentToolRowByKey(int step) =>
      find.byKey(AgentChatKeys.agentToolRow(step));
  static Finder get agentToolName =>
      find.bySemanticsIdentifier(AgentChatIds.agentToolName);
  static Finder agentToolNameByKey(int step) =>
      find.byKey(AgentChatKeys.agentToolName(step));
  static Finder get agentToolObject =>
      find.bySemanticsIdentifier(AgentChatIds.agentToolObject);
  static Finder agentToolObjectByKey(int step) =>
      find.byKey(AgentChatKeys.agentToolObject(step));
  static Finder get agentToolOutcome =>
      find.bySemanticsIdentifier(AgentChatIds.agentToolOutcome);
  static Finder agentToolOutcomeByKey(int step) =>
      find.byKey(AgentChatKeys.agentToolOutcome(step));
  static Finder get agentConfirmCard =>
      find.bySemanticsIdentifier(AgentChatIds.agentConfirmCard);
  static Finder get agentConfirmCardByKey =>
      find.byKey(AgentChatKeys.agentConfirmCard);
  static Finder get agentConfirmAddress =>
      find.bySemanticsIdentifier(AgentChatIds.agentConfirmAddress);
  static Finder get agentConfirmAddressByKey =>
      find.byKey(AgentChatKeys.agentConfirmAddress);
  static Finder get agentConfirmSameName =>
      find.bySemanticsIdentifier(AgentChatIds.agentConfirmSameName);
  static Finder get agentConfirmSameNameByKey =>
      find.byKey(AgentChatKeys.agentConfirmSameName);
  static Finder get agentConfirmDecline =>
      find.bySemanticsIdentifier(AgentChatIds.agentConfirmDecline);
  static Finder get agentConfirmDeclineByKey =>
      find.byKey(AgentChatKeys.agentConfirmDecline);
  static Finder get agentConfirmSend =>
      find.bySemanticsIdentifier(AgentChatIds.agentConfirmSend);
  static Finder get agentConfirmSendByKey =>
      find.byKey(AgentChatKeys.agentConfirmSend);
  static Finder get agentInput =>
      find.bySemanticsIdentifier(AgentChatIds.agentInput);
  static Finder get agentInputByKey => find.byKey(AgentChatKeys.agentInput);
  static Finder get agentSend =>
      find.bySemanticsIdentifier(AgentChatIds.agentSend);
  static Finder get agentSendByKey => find.byKey(AgentChatKeys.agentSend);
  static Finder get agentClear =>
      find.bySemanticsIdentifier(AgentChatIds.agentClear);
  static Finder get agentClearByKey => find.byKey(AgentChatKeys.agentClear);
  static Finder get agentNewChat =>
      find.bySemanticsIdentifier(AgentChatIds.agentNewChat);
  static Finder get agentNewChatByKey => find.byKey(AgentChatKeys.agentNewChat);
  static Finder get agentMcp =>
      find.bySemanticsIdentifier(AgentChatIds.agentMcp);
  static Finder get agentMcpByKey => find.byKey(AgentChatKeys.agentMcp);
  static Finder get agentConfirmText =>
      find.bySemanticsIdentifier(AgentChatIds.agentConfirmText);
  static Finder get agentConfirmTextByKey =>
      find.byKey(AgentChatKeys.agentConfirmText);
  static Finder get agentNoModel =>
      find.bySemanticsIdentifier(AgentChatIds.agentNoModel);
  static Finder get agentNoModelByKey => find.byKey(AgentChatKeys.agentNoModel);
  static Finder get agentChooseModel =>
      find.bySemanticsIdentifier(AgentChatIds.agentChooseModel);
  static Finder get agentChooseModelByKey =>
      find.byKey(AgentChatKeys.agentChooseModel);
  static Finder get agentModelFailed =>
      find.bySemanticsIdentifier(AgentChatIds.agentModelFailed);
  static Finder get agentModelFailedByKey =>
      find.byKey(AgentChatKeys.agentModelFailed);
  static Finder get agentModelFailedWhy =>
      find.bySemanticsIdentifier(AgentChatIds.agentModelFailedWhy);
  static Finder get agentModelFailedWhyByKey =>
      find.byKey(AgentChatKeys.agentModelFailedWhy);
  static Finder get agentModelRetry =>
      find.bySemanticsIdentifier(AgentChatIds.agentModelRetry);
  static Finder get agentModelRetryByKey =>
      find.byKey(AgentChatKeys.agentModelRetry);
  static Finder get agentModelChip =>
      find.bySemanticsIdentifier(AgentChatIds.agentModelChip);
  static Finder get agentModelChipByKey =>
      find.byKey(AgentChatKeys.agentModelChip);
  static Finder get agentProviderSelect =>
      find.bySemanticsIdentifier(AgentChatIds.agentProviderSelect);
  static Finder get agentProviderSelectByKey =>
      find.byKey(AgentChatKeys.agentProviderSelect);
  static Finder get agentModelOption =>
      find.bySemanticsIdentifier(AgentChatIds.agentModelOption);
  static Finder agentModelOptionByKey(String model) =>
      find.byKey(AgentChatKeys.agentModelOption(model));
  static Finder get agentModelManual =>
      find.bySemanticsIdentifier(AgentChatIds.agentModelManual);
  static Finder get agentModelManualByKey =>
      find.byKey(AgentChatKeys.agentModelManual);
  static Finder get agentModelUse =>
      find.bySemanticsIdentifier(AgentChatIds.agentModelUse);
  static Finder get agentModelUseByKey =>
      find.byKey(AgentChatKeys.agentModelUse);
  static Finder get agentEffortSelect =>
      find.bySemanticsIdentifier(AgentChatIds.agentEffortSelect);
  static Finder get agentEffortSelectByKey =>
      find.byKey(AgentChatKeys.agentEffortSelect);
  static Finder get agentHubTask =>
      find.bySemanticsIdentifier(AgentChatIds.agentHubTask);
  static Finder get agentHubTaskByKey => find.byKey(AgentChatKeys.agentHubTask);
  static Finder get agentHubTaskError =>
      find.bySemanticsIdentifier(AgentChatIds.agentHubTaskError);
  static Finder get agentHubTaskDetails =>
      find.bySemanticsIdentifier(AgentChatIds.agentHubTaskDetails);
  static Finder get agentHubOverview =>
      find.bySemanticsIdentifier(AgentChatIds.agentHubOverview);
  static Finder get agentHubOverviewByKey =>
      find.byKey(AgentChatKeys.agentHubOverview);
  static Finder get agentTyping =>
      find.bySemanticsIdentifier(AgentChatIds.agentTyping);
  static Finder get agentTypingByKey => find.byKey(AgentChatKeys.agentTyping);
  static Finder get agentModelPicker =>
      find.bySemanticsIdentifier(AgentChatIds.agentModelPicker);
  static Finder get agentModelPickerByKey =>
      find.byKey(AgentChatKeys.agentModelPicker);
  static Finder get agentEffortOptionAuto =>
      find.bySemanticsIdentifier(AgentChatIds.agentEffortOptionAuto);
  static Finder get agentEffortOptionAutoByKey =>
      find.byKey(AgentChatKeys.agentEffortOptionAuto);
  static Finder get agentEffortOptionLow =>
      find.bySemanticsIdentifier(AgentChatIds.agentEffortOptionLow);
  static Finder get agentEffortOptionLowByKey =>
      find.byKey(AgentChatKeys.agentEffortOptionLow);
  static Finder get agentEffortOptionMedium =>
      find.bySemanticsIdentifier(AgentChatIds.agentEffortOptionMedium);
  static Finder get agentEffortOptionMediumByKey =>
      find.byKey(AgentChatKeys.agentEffortOptionMedium);
  static Finder get agentEffortOptionHigh =>
      find.bySemanticsIdentifier(AgentChatIds.agentEffortOptionHigh);
  static Finder get agentEffortOptionHighByKey =>
      find.byKey(AgentChatKeys.agentEffortOptionHigh);
  static Finder get agentEffortOptionXhigh =>
      find.bySemanticsIdentifier(AgentChatIds.agentEffortOptionXhigh);
  static Finder get agentEffortOptionXhighByKey =>
      find.byKey(AgentChatKeys.agentEffortOptionXhigh);
  static Finder get agentEffortOptionMax =>
      find.bySemanticsIdentifier(AgentChatIds.agentEffortOptionMax);
  static Finder get agentEffortOptionMaxByKey =>
      find.byKey(AgentChatKeys.agentEffortOptionMax);
  static Finder get agentEmptyChat =>
      find.bySemanticsIdentifier(AgentChatIds.agentEmptyChat);
  static Finder get agentEmptyChatByKey =>
      find.byKey(AgentChatKeys.agentEmptyChat);
  static Finder get agentBack =>
      find.bySemanticsIdentifier(AgentChatIds.agentBack);
  static Finder get agentBackByKey => find.byKey(AgentChatKeys.agentBack);
  static Finder get agentSignedOutNote =>
      find.bySemanticsIdentifier(AgentChatIds.agentSignedOutNote);
  static Finder get agentSignedOutNoteByKey =>
      find.byKey(AgentChatKeys.agentSignedOutNote);
  static Finder get agentStoreUnavailable =>
      find.bySemanticsIdentifier(AgentChatIds.agentStoreUnavailable);
  static Finder get agentStoreUnavailableByKey =>
      find.byKey(AgentChatKeys.agentStoreUnavailable);
  static Finder get agentStartOver =>
      find.bySemanticsIdentifier(AgentChatIds.agentStartOver);
  static Finder get agentStartOverByKey =>
      find.byKey(AgentChatKeys.agentStartOver);
  static Finder get agentStartOverConfirm =>
      find.bySemanticsIdentifier(AgentChatIds.agentStartOverConfirm);
  static Finder get agentStartOverConfirmByKey =>
      find.byKey(AgentChatKeys.agentStartOverConfirm);
  static Finder get agentUserMessage =>
      find.bySemanticsIdentifier(AgentChatIds.agentUserMessage);
  static Finder get agentUserMessageByKey =>
      find.byKey(AgentChatKeys.agentUserMessage);
  static Finder get agentReply =>
      find.bySemanticsIdentifier(AgentChatIds.agentReply);
  static Finder get agentReplyByKey => find.byKey(AgentChatKeys.agentReply);
  static Finder get agentError =>
      find.bySemanticsIdentifier(AgentChatIds.agentError);
  static Finder get agentErrorByKey => find.byKey(AgentChatKeys.agentError);
}

abstract final class AgentMcpFinders {
  static Finder get mcpCommand =>
      find.bySemanticsIdentifier(AgentMcpIds.mcpCommand);
  static Finder get mcpCommandByKey => find.byKey(AgentMcpKeys.mcpCommand);
  static Finder get mcpArgs => find.bySemanticsIdentifier(AgentMcpIds.mcpArgs);
  static Finder get mcpArgsByKey => find.byKey(AgentMcpKeys.mcpArgs);
  static Finder get mcpConnect =>
      find.bySemanticsIdentifier(AgentMcpIds.mcpConnect);
  static Finder get mcpConnectByKey => find.byKey(AgentMcpKeys.mcpConnect);
  static Finder get mcpError =>
      find.bySemanticsIdentifier(AgentMcpIds.mcpError);
  static Finder get mcpErrorByKey => find.byKey(AgentMcpKeys.mcpError);
  static Finder get mcpResult =>
      find.bySemanticsIdentifier(AgentMcpIds.mcpResult);
  static Finder get mcpResultByKey => find.byKey(AgentMcpKeys.mcpResult);
  static Finder get mcpConfirmDialog =>
      find.bySemanticsIdentifier(AgentMcpIds.mcpConfirmDialog);
  static Finder get mcpConfirmDialogByKey =>
      find.byKey(AgentMcpKeys.mcpConfirmDialog);
  static Finder get mcpConfirmYes =>
      find.bySemanticsIdentifier(AgentMcpIds.mcpConfirmYes);
  static Finder get mcpConfirmYesByKey =>
      find.byKey(AgentMcpKeys.mcpConfirmYes);
  static Finder get mcpConfirmNo =>
      find.bySemanticsIdentifier(AgentMcpIds.mcpConfirmNo);
  static Finder get mcpConfirmNoByKey => find.byKey(AgentMcpKeys.mcpConfirmNo);
  static Finder get mcpArgsInput =>
      find.bySemanticsIdentifier(AgentMcpIds.mcpArgsInput);
  static Finder get mcpArgsInputByKey => find.byKey(AgentMcpKeys.mcpArgsInput);
  static Finder get mcpArgsOk =>
      find.bySemanticsIdentifier(AgentMcpIds.mcpArgsOk);
  static Finder get mcpArgsOkByKey => find.byKey(AgentMcpKeys.mcpArgsOk);
  static Finder get mcpTool => find.bySemanticsIdentifier(AgentMcpIds.mcpTool);
  static Finder mcpToolByKey(String toolName) =>
      find.byKey(AgentMcpKeys.mcpTool(toolName));
}

abstract final class LocalHomeFinders {
  static Finder get localSearch =>
      find.bySemanticsIdentifier(LocalHomeIds.localSearch);
  static Finder get localSearchByKey => find.byKey(LocalHomeKeys.localSearch);
  static Finder get localAddAccount =>
      find.bySemanticsIdentifier(LocalHomeIds.localAddAccount);
  static Finder get localAddAccountByKey =>
      find.byKey(LocalHomeKeys.localAddAccount);
  static Finder get localAddAccountAction =>
      find.bySemanticsIdentifier(LocalHomeIds.localAddAccountAction);
  static Finder get localAddAccountActionByKey =>
      find.byKey(LocalHomeKeys.localAddAccountAction);
  static Finder get localDirectoryNote =>
      find.bySemanticsIdentifier(LocalHomeIds.localDirectoryNote);
  static Finder get localDirectoryNoteByKey =>
      find.byKey(LocalHomeKeys.localDirectoryNote);
  static Finder get localDirectoryAddAccount =>
      find.bySemanticsIdentifier(LocalHomeIds.localDirectoryAddAccount);
  static Finder get localDirectoryAddAccountByKey =>
      find.byKey(LocalHomeKeys.localDirectoryAddAccount);
  static Finder get localSettingsAddAccount =>
      find.bySemanticsIdentifier(LocalHomeIds.localSettingsAddAccount);
  static Finder get localSettingsAddAccountByKey =>
      find.byKey(LocalHomeKeys.localSettingsAddAccount);
  static Finder get localSettingsAgent =>
      find.bySemanticsIdentifier(LocalHomeIds.localSettingsAgent);
  static Finder get localSettingsAgentByKey =>
      find.byKey(LocalHomeKeys.localSettingsAgent);
  static Finder get localSettingsApp =>
      find.bySemanticsIdentifier(LocalHomeIds.localSettingsApp);
  static Finder get localSettingsAppByKey =>
      find.byKey(LocalHomeKeys.localSettingsApp);
  static Finder get localSettingsAbout =>
      find.bySemanticsIdentifier(LocalHomeIds.localSettingsAbout);
  static Finder get localSettingsAboutByKey =>
      find.byKey(LocalHomeKeys.localSettingsAbout);
}

abstract final class AccountSwitchFinders {
  static Finder get accountSwitchOpen =>
      find.bySemanticsIdentifier(AccountSwitchIds.accountSwitchOpen);
  static Finder get accountSwitchOpenByKey =>
      find.byKey(AccountSwitchKeys.accountSwitchOpen);
  static Finder get accountSwitchRows =>
      find.bySemanticsIdentifier(AccountSwitchIds.accountSwitchRows);
  static Finder get accountSwitchRowsByKey =>
      find.byKey(AccountSwitchKeys.accountSwitchRows);
  static Finder get accountSwitchAddAccount =>
      find.bySemanticsIdentifier(AccountSwitchIds.accountSwitchAddAccount);
  static Finder get accountSwitchAddAccountByKey =>
      find.byKey(AccountSwitchKeys.accountSwitchAddAccount);
  static Finder get accountSwitchLogout =>
      find.bySemanticsIdentifier(AccountSwitchIds.accountSwitchLogout);
  static Finder get accountSwitchLogoutByKey =>
      find.byKey(AccountSwitchKeys.accountSwitchLogout);
}

abstract final class BackupFinders {
  static Finder get backupEnable =>
      find.bySemanticsIdentifier(BackupIds.backupEnable);
  static Finder get backupEnableByKey => find.byKey(BackupKeys.backupEnable);
  static Finder get backupKeyNote =>
      find.bySemanticsIdentifier(BackupIds.backupKeyNote);
  static Finder get backupKeyNoteByKey => find.byKey(BackupKeys.backupKeyNote);
  static Finder get backupKeyUnsavedNote =>
      find.bySemanticsIdentifier(BackupIds.backupKeyUnsavedNote);
  static Finder get backupKeyUnsavedNoteByKey =>
      find.byKey(BackupKeys.backupKeyUnsavedNote);
  static Finder get backupShowKey =>
      find.bySemanticsIdentifier(BackupIds.backupShowKey);
  static Finder get backupShowKeyByKey => find.byKey(BackupKeys.backupShowKey);
  static Finder get backupCopyKey =>
      find.bySemanticsIdentifier(BackupIds.backupCopyKey);
  static Finder get backupCopyKeyByKey => find.byKey(BackupKeys.backupCopyKey);
  static Finder get backupKeySaved =>
      find.bySemanticsIdentifier(BackupIds.backupKeySaved);
  static Finder get backupKeySavedByKey =>
      find.byKey(BackupKeys.backupKeySaved);
  static Finder get backupCheckKey =>
      find.bySemanticsIdentifier(BackupIds.backupCheckKey);
  static Finder get backupCheckKeyByKey =>
      find.byKey(BackupKeys.backupCheckKey);
  static Finder get backupCheckInput =>
      find.bySemanticsIdentifier(BackupIds.backupCheckInput);
  static Finder get backupCheckInputByKey =>
      find.byKey(BackupKeys.backupCheckInput);
  static Finder get backupCheckConfirm =>
      find.bySemanticsIdentifier(BackupIds.backupCheckConfirm);
  static Finder get backupCheckConfirmByKey =>
      find.byKey(BackupKeys.backupCheckConfirm);
  static Finder get backupCheckResult =>
      find.bySemanticsIdentifier(BackupIds.backupCheckResult);
  static Finder get backupCheckResultByKey =>
      find.byKey(BackupKeys.backupCheckResult);
  static Finder get backupNewKey =>
      find.bySemanticsIdentifier(BackupIds.backupNewKey);
  static Finder get backupNewKeyByKey => find.byKey(BackupKeys.backupNewKey);
  static Finder get stateTitle =>
      find.bySemanticsIdentifier(BackupIds.stateTitle);
  static Finder get stateTitleByKey => find.byKey(BackupKeys.stateTitle);
}

abstract final class AgentListEntryFinders {
  static Finder get agentListEntry =>
      find.bySemanticsIdentifier(AgentListEntryIds.agentListEntry);
  static Finder get agentListEntryByKey =>
      find.byKey(AgentListEntryKeys.agentListEntry);
  static Finder get agentListEntrySetup =>
      find.bySemanticsIdentifier(AgentListEntryIds.agentListEntrySetup);
  static Finder get agentListEntrySetupByKey =>
      find.byKey(AgentListEntryKeys.agentListEntrySetup);
  static Finder get agentListUnavailable =>
      find.bySemanticsIdentifier(AgentListEntryIds.agentListUnavailable);
  static Finder get agentListUnavailableByKey =>
      find.byKey(AgentListEntryKeys.agentListUnavailable);
  static Finder get agentListChat =>
      find.bySemanticsIdentifier(AgentListEntryIds.agentListChat);
  static Finder agentListChatByKey(String chatId) =>
      find.byKey(AgentListEntryKeys.agentListChat(chatId));
  static Finder get agentListNewChat =>
      find.bySemanticsIdentifier(AgentListEntryIds.agentListNewChat);
  static Finder get agentListNewChatByKey =>
      find.byKey(AgentListEntryKeys.agentListNewChat);
  static Finder get agentListDeleteConfirm =>
      find.bySemanticsIdentifier(AgentListEntryIds.agentListDeleteConfirm);
  static Finder get agentListDeleteConfirmByKey =>
      find.byKey(AgentListEntryKeys.agentListDeleteConfirm);
  static Finder get agentListRename =>
      find.bySemanticsIdentifier(AgentListEntryIds.agentListRename);
  static Finder get agentListRenameByKey =>
      find.byKey(AgentListEntryKeys.agentListRename);
  static Finder get agentListDelete =>
      find.bySemanticsIdentifier(AgentListEntryIds.agentListDelete);
  static Finder get agentListDeleteByKey =>
      find.byKey(AgentListEntryKeys.agentListDelete);
  static Finder get agentListRenameField =>
      find.bySemanticsIdentifier(AgentListEntryIds.agentListRenameField);
  static Finder get agentListRenameFieldByKey =>
      find.byKey(AgentListEntryKeys.agentListRenameField);
  static Finder get agentListRenameConfirm =>
      find.bySemanticsIdentifier(AgentListEntryIds.agentListRenameConfirm);
  static Finder get agentListRenameConfirmByKey =>
      find.byKey(AgentListEntryKeys.agentListRenameConfirm);
}

abstract final class AgentSettingsFinders {
  static Finder get agentKeyInput =>
      find.bySemanticsIdentifier(AgentSettingsIds.agentKeyInput);
  static Finder agentKeyInputByKey(String providerId) =>
      find.byKey(AgentSettingsKeys.agentKeyInput(providerId));
  static Finder get agentKeySave =>
      find.bySemanticsIdentifier(AgentSettingsIds.agentKeySave);
  static Finder agentKeySaveByKey(String providerId) =>
      find.byKey(AgentSettingsKeys.agentKeySave(providerId));
  static Finder get agentKeyMasked =>
      find.bySemanticsIdentifier(AgentSettingsIds.agentKeyMasked);
  static Finder agentKeyMaskedByKey(String providerId) =>
      find.byKey(AgentSettingsKeys.agentKeyMasked(providerId));
  static Finder get agentKeyRemove =>
      find.bySemanticsIdentifier(AgentSettingsIds.agentKeyRemove);
  static Finder agentKeyRemoveByKey(String providerId) =>
      find.byKey(AgentSettingsKeys.agentKeyRemove(providerId));
  static Finder get agentProviderRow =>
      find.bySemanticsIdentifier(AgentSettingsIds.agentProviderRow);
  static Finder agentProviderRowByKey(String providerId) =>
      find.byKey(AgentSettingsKeys.agentProviderRow(providerId));
  static Finder get agentProviderActive =>
      find.bySemanticsIdentifier(AgentSettingsIds.agentProviderActive);
  static Finder agentProviderActiveByKey(String providerId) =>
      find.byKey(AgentSettingsKeys.agentProviderActive(providerId));
  static Finder get agentProviderSelect =>
      find.bySemanticsIdentifier(AgentSettingsIds.agentProviderSelect);
  static Finder get agentProviderSelectByKey =>
      find.byKey(AgentSettingsKeys.agentProviderSelect);
  static Finder get agentCustomBase =>
      find.bySemanticsIdentifier(AgentSettingsIds.agentCustomBase);
  static Finder get agentCustomBaseByKey =>
      find.byKey(AgentSettingsKeys.agentCustomBase);
  static Finder get agentModelField =>
      find.bySemanticsIdentifier(AgentSettingsIds.agentModelField);
  static Finder get agentModelFieldByKey =>
      find.byKey(AgentSettingsKeys.agentModelField);
  static Finder get agentModelLoad =>
      find.bySemanticsIdentifier(AgentSettingsIds.agentModelLoad);
  static Finder get agentModelLoadByKey =>
      find.byKey(AgentSettingsKeys.agentModelLoad);
  static Finder get agentEffortSelect =>
      find.bySemanticsIdentifier(AgentSettingsIds.agentEffortSelect);
  static Finder get agentEffortSelectByKey =>
      find.byKey(AgentSettingsKeys.agentEffortSelect);
  static Finder get agentMaxTokensField =>
      find.bySemanticsIdentifier(AgentSettingsIds.agentMaxTokensField);
  static Finder get agentMaxTokensFieldByKey =>
      find.byKey(AgentSettingsKeys.agentMaxTokensField);
  static Finder get agentAccessRoom =>
      find.bySemanticsIdentifier(AgentSettingsIds.agentAccessRoom);
  static Finder agentAccessRoomByKey(String roomId) =>
      find.byKey(AgentSettingsKeys.agentAccessRoom(roomId));
  static Finder get agentAccessRevoke =>
      find.bySemanticsIdentifier(AgentSettingsIds.agentAccessRevoke);
  static Finder agentAccessRevokeByKey(String roomId) =>
      find.byKey(AgentSettingsKeys.agentAccessRevoke(roomId));
  static Finder get agentAccessEmpty =>
      find.bySemanticsIdentifier(AgentSettingsIds.agentAccessEmpty);
  static Finder get agentAccessEmptyByKey =>
      find.byKey(AgentSettingsKeys.agentAccessEmpty);
}

abstract final class StoryComposerFinders {
  static Finder get storyPickCamera =>
      find.bySemanticsIdentifier(StoryComposerIds.storyPickCamera);
  static Finder get storyPickCameraByKey =>
      find.byKey(StoryComposerKeys.storyPickCamera);
  static Finder get storyPickPhoto =>
      find.bySemanticsIdentifier(StoryComposerIds.storyPickPhoto);
  static Finder get storyPickPhotoByKey =>
      find.byKey(StoryComposerKeys.storyPickPhoto);
  static Finder get storyPickVideo =>
      find.bySemanticsIdentifier(StoryComposerIds.storyPickVideo);
  static Finder get storyPickVideoByKey =>
      find.byKey(StoryComposerKeys.storyPickVideo);
  static Finder get storyPreviewGesture =>
      find.bySemanticsIdentifier(StoryComposerIds.storyPreviewGesture);
  static Finder get storyPreviewGestureByKey =>
      find.byKey(StoryComposerKeys.storyPreviewGesture);
  static Finder get storyCaptionField =>
      find.bySemanticsIdentifier(StoryComposerIds.storyCaptionField);
  static Finder get storyCaptionFieldByKey =>
      find.byKey(StoryComposerKeys.storyCaptionField);
  static Finder get storyPostButton =>
      find.bySemanticsIdentifier(StoryComposerIds.storyPostButton);
  static Finder get storyPostButtonByKey =>
      find.byKey(StoryComposerKeys.storyPostButton);
  static Finder get storyChangeMedia =>
      find.bySemanticsIdentifier(StoryComposerIds.storyChangeMedia);
  static Finder get storyChangeMediaByKey =>
      find.byKey(StoryComposerKeys.storyChangeMedia);
}

abstract final class AdaptiveShellFinders {
  static Finder get sidebarResizeHandle =>
      find.bySemanticsIdentifier(AdaptiveShellIds.sidebarResizeHandle);
  static Finder get sidebarResizeHandleByKey =>
      find.byKey(AdaptiveShellKeys.sidebarResizeHandle);
  static Finder get sidebarCollapseButton =>
      find.bySemanticsIdentifier(AdaptiveShellIds.sidebarCollapseButton);
  static Finder get sidebarCollapseButtonByKey =>
      find.byKey(AdaptiveShellKeys.sidebarCollapseButton);
}

abstract final class HubOverviewFinders {
  static Finder get project =>
      find.bySemanticsIdentifier(HubOverviewIds.project);
  static Finder get projectCurrent =>
      find.bySemanticsIdentifier(HubOverviewIds.projectCurrent);
  static Finder get projectFilter =>
      find.bySemanticsIdentifier(HubOverviewIds.projectFilter);
  static Finder get noProject =>
      find.bySemanticsIdentifier(HubOverviewIds.noProject);
  static Finder get moreOpen =>
      find.bySemanticsIdentifier(HubOverviewIds.moreOpen);
  static Finder get newTask =>
      find.bySemanticsIdentifier(HubOverviewIds.newTask);
  static Finder get addTask =>
      find.bySemanticsIdentifier(HubOverviewIds.addTask);
  static Finder get columnOpen =>
      find.bySemanticsIdentifier(HubOverviewIds.columnOpen);
  static Finder get columnClosed =>
      find.bySemanticsIdentifier(HubOverviewIds.columnClosed);
  static Finder get columnWork =>
      find.bySemanticsIdentifier(HubOverviewIds.columnWork);
  static Finder get depGraph =>
      find.bySemanticsIdentifier(HubOverviewIds.depGraph);
  static Finder get progress =>
      find.bySemanticsIdentifier(HubOverviewIds.progress);
  static Finder get columnReview =>
      find.bySemanticsIdentifier(HubOverviewIds.columnReview);
  static Finder get columnCi =>
      find.bySemanticsIdentifier(HubOverviewIds.columnCi);
  static Finder get reviewMarks =>
      find.bySemanticsIdentifier(HubOverviewIds.reviewMarks);
  static Finder get tempo => find.bySemanticsIdentifier(HubOverviewIds.tempo);
  static Finder get machines =>
      find.bySemanticsIdentifier(HubOverviewIds.machines);
  static Finder get resources =>
      find.bySemanticsIdentifier(HubOverviewIds.resources);
  static Finder get navLaws =>
      find.bySemanticsIdentifier(HubOverviewIds.navLaws);
  static Finder get navJournal =>
      find.bySemanticsIdentifier(HubOverviewIds.navJournal);
  static Finder get navResources =>
      find.bySemanticsIdentifier(HubOverviewIds.navResources);
  static Finder get navLines =>
      find.bySemanticsIdentifier(HubOverviewIds.navLines);
  static Finder get presenceMore =>
      find.bySemanticsIdentifier(HubOverviewIds.presenceMore);
  static Finder get presenceAll =>
      find.bySemanticsIdentifier(HubOverviewIds.presenceAll);
  static Finder get resourcesSearch =>
      find.bySemanticsIdentifier(HubOverviewIds.resourcesSearch);
  static Finder get resourcesKind =>
      find.bySemanticsIdentifier(HubOverviewIds.resourcesKind);
  static Finder resourcesKindByKey(String kind) =>
      find.byKey(HubOverviewKeys.resourcesKind(kind));
  static Finder get resourcesRow =>
      find.bySemanticsIdentifier(HubOverviewIds.resourcesRow);
  static Finder resourcesRowByKey(String name) =>
      find.byKey(HubOverviewKeys.resourcesRow(name));
  static Finder get resourcesCount =>
      find.bySemanticsIdentifier(HubOverviewIds.resourcesCount);
  static Finder get resourcesPrev =>
      find.bySemanticsIdentifier(HubOverviewIds.resourcesPrev);
  static Finder get resourcesNext =>
      find.bySemanticsIdentifier(HubOverviewIds.resourcesNext);
  static Finder get resourcesDepth =>
      find.bySemanticsIdentifier(HubOverviewIds.resourcesDepth);
  static Finder resourcesDepthByKey(String steps) =>
      find.byKey(HubOverviewKeys.resourcesDepth(steps));
  static Finder get resourcesTree =>
      find.bySemanticsIdentifier(HubOverviewIds.resourcesTree);
  static Finder get resourcesPartial =>
      find.bySemanticsIdentifier(HubOverviewIds.resourcesPartial);
  static Finder get resourcesEmpty =>
      find.bySemanticsIdentifier(HubOverviewIds.resourcesEmpty);
  static Finder get resource =>
      find.bySemanticsIdentifier(HubOverviewIds.resource);
  static Finder resourceByKey(String name) =>
      find.byKey(HubOverviewKeys.resource(name));
  static Finder get resourceCaption =>
      find.bySemanticsIdentifier(HubOverviewIds.resourceCaption);
  static Finder get morningReport =>
      find.bySemanticsIdentifier(HubOverviewIds.morningReport);
  static Finder get whatsNew =>
      find.bySemanticsIdentifier(HubOverviewIds.whatsNew);
  static Finder get newTaskOpen =>
      find.bySemanticsIdentifier(HubOverviewIds.newTaskOpen);
  static Finder get taskStatus =>
      find.bySemanticsIdentifier(HubOverviewIds.taskStatus);
  static Finder get taskMeta =>
      find.bySemanticsIdentifier(HubOverviewIds.taskMeta);
  static Finder get taskText =>
      find.bySemanticsIdentifier(HubOverviewIds.taskText);
  static Finder get taskTextPartial =>
      find.bySemanticsIdentifier(HubOverviewIds.taskTextPartial);
  static Finder get taskHistory =>
      find.bySemanticsIdentifier(HubOverviewIds.taskHistory);
  static Finder get invite => find.bySemanticsIdentifier(HubOverviewIds.invite);
  static Finder get connect =>
      find.bySemanticsIdentifier(HubOverviewIds.connect);
  static Finder get syncState =>
      find.bySemanticsIdentifier(HubOverviewIds.syncState);
  static Finder get keyUnavailable =>
      find.bySemanticsIdentifier(HubOverviewIds.keyUnavailable);
  static Finder get loadLine =>
      find.bySemanticsIdentifier(HubOverviewIds.loadLine);
  static Finder get loadRetry =>
      find.bySemanticsIdentifier(HubOverviewIds.loadRetry);
  static Finder get entry => find.bySemanticsIdentifier(HubOverviewIds.entry);
  static Finder get rowState =>
      find.bySemanticsIdentifier(HubOverviewIds.rowState);
  static Finder get link => find.bySemanticsIdentifier(HubOverviewIds.link);
  static Finder get hintConnect =>
      find.bySemanticsIdentifier(HubOverviewIds.hintConnect);
  static Finder get closedToggle =>
      find.bySemanticsIdentifier(HubOverviewIds.closedToggle);
  static Finder get errorLine =>
      find.bySemanticsIdentifier(HubOverviewIds.errorLine);
  static Finder get errorDetails =>
      find.bySemanticsIdentifier(HubOverviewIds.errorDetails);
  static Finder get errorDetailsText =>
      find.bySemanticsIdentifier(HubOverviewIds.errorDetailsText);
  static Finder get errorDetailsCopy =>
      find.bySemanticsIdentifier(HubOverviewIds.errorDetailsCopy);
  static Finder get errorDetailsClose =>
      find.bySemanticsIdentifier(HubOverviewIds.errorDetailsClose);
  static Finder get emptyHint =>
      find.bySemanticsIdentifier(HubOverviewIds.emptyHint);
  static Finder get codeError =>
      find.bySemanticsIdentifier(HubOverviewIds.codeError);
  static Finder get projectHead =>
      find.bySemanticsIdentifier(HubOverviewIds.projectHead);
  static Finder get metric => find.bySemanticsIdentifier(HubOverviewIds.metric);
  static Finder get cardStatus =>
      find.bySemanticsIdentifier(HubOverviewIds.cardStatus);
  static Finder cardStatusByKey(String taskId) =>
      find.byKey(HubOverviewKeys.cardStatus(taskId));
  static Finder get cardMark =>
      find.bySemanticsIdentifier(HubOverviewIds.cardMark);
  static Finder cardMarkByKey(String taskId) =>
      find.byKey(HubOverviewKeys.cardMark(taskId));
  static Finder get cardPriority =>
      find.bySemanticsIdentifier(HubOverviewIds.cardPriority);
  static Finder cardPriorityByKey(String taskId) =>
      find.byKey(HubOverviewKeys.cardPriority(taskId));
  static Finder get cardAssignee =>
      find.bySemanticsIdentifier(HubOverviewIds.cardAssignee);
  static Finder cardAssigneeByKey(String taskId) =>
      find.byKey(HubOverviewKeys.cardAssignee(taskId));
  static Finder get cardUpdated =>
      find.bySemanticsIdentifier(HubOverviewIds.cardUpdated);
  static Finder cardUpdatedByKey(String taskId) =>
      find.byKey(HubOverviewKeys.cardUpdated(taskId));
}

abstract final class FleetHubFinders {
  static Finder get space => find.bySemanticsIdentifier(FleetHubIds.space);
  static Finder get spaceByKey => find.byKey(FleetHubKeys.space);
  static Finder get sync => find.bySemanticsIdentifier(FleetHubIds.sync);
  static Finder get projectRoom =>
      find.bySemanticsIdentifier(FleetHubIds.projectRoom);
  static Finder get projectRoomByKey => find.byKey(FleetHubKeys.projectRoom);
  static Finder get agentContact =>
      find.bySemanticsIdentifier(FleetHubIds.agentContact);
  static Finder get agentContactByKey => find.byKey(FleetHubKeys.agentContact);
  static Finder get taskCard =>
      find.bySemanticsIdentifier(FleetHubIds.taskCard);
  static Finder get taskStatus =>
      find.bySemanticsIdentifier(FleetHubIds.taskStatus);
  static Finder get taskThread =>
      find.bySemanticsIdentifier(FleetHubIds.taskThread);
  static Finder get agentStep =>
      find.bySemanticsIdentifier(FleetHubIds.agentStep);
  static Finder get hubBoard =>
      find.bySemanticsIdentifier(FleetHubIds.hubBoard);
  static Finder get hubTaskButton =>
      find.bySemanticsIdentifier(FleetHubIds.hubTaskButton);
}

abstract final class AppShellFinders {
  static Finder get root => find.bySemanticsIdentifier(AppShellIds.root);
  static Finder get rootByKey => find.byKey(AppShellKeys.root);
  static Finder get rail => find.bySemanticsIdentifier(AppShellIds.rail);
  static Finder get railByKey => find.byKey(AppShellKeys.rail);
  static Finder get railNewChat =>
      find.bySemanticsIdentifier(AppShellIds.railNewChat);
  static Finder get railNewChatByKey => find.byKey(AppShellKeys.railNewChat);
  static Finder get railAvatar =>
      find.bySemanticsIdentifier(AppShellIds.railAvatar);
  static Finder get railAvatarByKey => find.byKey(AppShellKeys.railAvatar);
  static Finder get railChats =>
      find.bySemanticsIdentifier(AppShellIds.railChats);
  static Finder get railChatsByKey => find.byKey(AppShellKeys.railChats);
  static Finder get railHub => find.bySemanticsIdentifier(AppShellIds.railHub);
  static Finder get railHubByKey => find.byKey(AppShellKeys.railHub);
  static Finder get railDirectory =>
      find.bySemanticsIdentifier(AppShellIds.railDirectory);
  static Finder get railDirectoryByKey =>
      find.byKey(AppShellKeys.railDirectory);
  static Finder get railSettings =>
      find.bySemanticsIdentifier(AppShellIds.railSettings);
  static Finder get railSettingsByKey => find.byKey(AppShellKeys.railSettings);
  static Finder get tabBar => find.bySemanticsIdentifier(AppShellIds.tabBar);
  static Finder get tabBarByKey => find.byKey(AppShellKeys.tabBar);
  static Finder get tabChats =>
      find.bySemanticsIdentifier(AppShellIds.tabChats);
  static Finder get tabChatsByKey => find.byKey(AppShellKeys.tabChats);
  static Finder get tabHub => find.bySemanticsIdentifier(AppShellIds.tabHub);
  static Finder get tabHubByKey => find.byKey(AppShellKeys.tabHub);
  static Finder get tabDirectory =>
      find.bySemanticsIdentifier(AppShellIds.tabDirectory);
  static Finder get tabDirectoryByKey => find.byKey(AppShellKeys.tabDirectory);
  static Finder get tabSettings =>
      find.bySemanticsIdentifier(AppShellIds.tabSettings);
  static Finder get tabSettingsByKey => find.byKey(AppShellKeys.tabSettings);
  static Finder get chatPane =>
      find.bySemanticsIdentifier(AppShellIds.chatPane);
  static Finder get chatPaneByKey => find.byKey(AppShellKeys.chatPane);
  static Finder get chatPaneEmpty =>
      find.bySemanticsIdentifier(AppShellIds.chatPaneEmpty);
  static Finder get chatPaneEmptyByKey =>
      find.byKey(AppShellKeys.chatPaneEmpty);
}

const Map<String, ValueKey<String>> keysBySemanticsId = {
  LoginIds.homeserver: LoginKeys.homeserver,
  LoginIds.username: LoginKeys.username,
  LoginIds.password: LoginKeys.password,
  LoginIds.signIn: LoginKeys.signIn,
  LoginIds.logo: LoginKeys.logo,
  LoginIds.addAccountClose: LoginKeys.addAccountClose,
  LoginIds.continueWithoutAccount: LoginKeys.continueWithoutAccount,
  LoginIds.addAccountNote: LoginKeys.addAccountNote,
  LoginIds.signInFocusRing: LoginKeys.signInFocusRing,
  LoginIds.connectionNote: LoginKeys.connectionNote,
  LoginIds.connectionWarning: LoginKeys.connectionWarning,
  LoginIds.wideForm: LoginKeys.wideForm,
  UserSettingsIds.loadingProfile: UserSettingsKeys.loadingProfile,
  UserSettingsIds.serverUnavailable: UserSettingsKeys.serverUnavailable,
  UserSettingsIds.customFieldsTimedOut: UserSettingsKeys.customFieldsTimedOut,
  UserSettingsIds.dangerZone: UserSettingsKeys.dangerZone,
  UserSettingsIds.appSettings: UserSettingsKeys.appSettings,
  UserSettingsIds.exportSession: UserSettingsKeys.exportSession,
  UserSettingsIds.exportExplanation: UserSettingsKeys.exportExplanation,
  UserSettingsIds.exportError: UserSettingsKeys.exportError,
  UserSettingsIds.exportSubmit: UserSettingsKeys.exportSubmit,
  ChatlistIds.bcChatListItemHighlightContainer: ChatlistKeys.bcChatListItemHighlightContainer,
  ChatlistIds.chatListItemDisambiguator: ChatlistKeys.chatListItemDisambiguator,
  ChatlistIds.moreFilters: ChatlistKeys.moreFilters,
  ChatlistIds.favouritesSectionHeader: ChatlistKeys.favouritesSectionHeader,
  ChatlistIds.inactiveSectionHeader: ChatlistKeys.inactiveSectionHeader,
  ChatlistIds.popupRoomOptions: ChatlistKeys.popupRoomOptions,
  ChatlistIds.menuJoinRoom: ChatlistKeys.menuJoinRoom,
  ChatlistIds.menuNewDm: ChatlistKeys.menuNewDm,
  ChatlistIds.menuNewGroup: ChatlistKeys.menuNewGroup,
  ChatlistIds.menuNewSpace: ChatlistKeys.menuNewSpace,
  ChatlistIds.menuHideEmpty: ChatlistKeys.menuHideEmpty,
  ChatlistIds.menuManualOrder: ChatlistKeys.menuManualOrder,
  ChatlistIds.roomPreview: ChatlistKeys.roomPreview,
  ChatlistIds.roomName: ChatlistKeys.roomName,
  ChatlistIds.menuLogout: ChatlistKeys.menuLogout,
  ChatlistIds.menuLogoutDevices: ChatlistKeys.menuLogoutDevices,
  ChatlistIds.searchField: ChatlistKeys.searchField,
  ChatlistIds.searchSummary: ChatlistKeys.searchSummary,
  AppSettingsIds.agentSettingsTile: AppSettingsKeys.agentSettingsTile,
  AppSettingsIds.agentMcpTile: AppSettingsKeys.agentMcpTile,
  MediaSettingsIds.mediaArchiveTile: MediaSettingsKeys.mediaArchiveTile,
  MediaSettingsIds.mediaArchiveDelete: MediaSettingsKeys.mediaArchiveDelete,
  RoomSettingsIds.autoSaveMedia: RoomSettingsKeys.autoSaveMedia,
  ChatIds.chatBack: ChatKeys.chatBack,
  ChatIds.encryptionStrip: ChatKeys.encryptionStrip,
  ChatIds.checkKeys: ChatKeys.checkKeys,
  ChatIds.messageRetryWords: ChatKeys.messageRetryWords,
  ChatIds.bcTimestampText: ChatKeys.bcTimestampText,
  ChatIds.chatHeaderRoomName: ChatKeys.chatHeaderRoomName,
  ChatIds.chatHeaderSubtitle: ChatKeys.chatHeaderSubtitle,
  ChatIds.chatComposerAttachFile: ChatKeys.chatComposerAttachFile,
  ChatIds.attachSheetCamera: ChatKeys.attachSheetCamera,
  ChatIds.attachSheetPhotos: ChatKeys.attachSheetPhotos,
  ChatIds.attachSheetFiles: ChatKeys.attachSheetFiles,
  ChatIds.attachSheetLocation: ChatKeys.attachSheetLocation,
  ChatIds.attachSheetLiveLocation: ChatKeys.attachSheetLiveLocation,
  ChatIds.attachSheetGif: ChatKeys.attachSheetGif,
  ChatIds.attachSheetScheduleSend: ChatKeys.attachSheetScheduleSend,
  ChatIds.recentFilesBrowse: ChatKeys.recentFilesBrowse,
  ChatIds.chatComposerEmojiEntry: ChatKeys.chatComposerEmojiEntry,
  ChatIds.chatComposerField: ChatKeys.chatComposerField,
  ChatIds.chatComposerStickerEntry: ChatKeys.chatComposerStickerEntry,
  ChatIds.chatSendButton: ChatKeys.chatSendButton,
  ChatIds.removeMetadataToggle: ChatKeys.removeMetadataToggle,
  ChatIds.timelineBox: ChatKeys.timelineBox,
  ChatIds.xEditHistoryDialog: ChatKeys.xEditHistoryDialog,
  ChatIds.xEditHistoryOpen: ChatKeys.xEditHistoryOpen,
  ChatIds.chatMenuEdit: ChatKeys.chatMenuEdit,
  ChatIds.chatMenuDelete: ChatKeys.chatMenuDelete,
  ChatIds.chatMenuReport: ChatKeys.chatMenuReport,
  ChatIds.chatDeleteConfirm: ChatKeys.chatDeleteConfirm,
  ChatIds.xTickDeleted: ChatKeys.xTickDeleted,
  ChatIds.xTickDelivered: ChatKeys.xTickDelivered,
  ChatIds.xTickRead: ChatKeys.xTickRead,
  ChatIds.xTickSent: ChatKeys.xTickSent,
  ChatIds.cancelUpload: ChatKeys.cancelUpload,
  ChatIds.uploadingIndicator: ChatKeys.uploadingIndicator,
  ChatIds.preparingFiles: ChatKeys.preparingFiles,
  ChatIds.cancelPreparingFiles: ChatKeys.cancelPreparingFiles,
  ChatIds.videoNoteBubble: ChatKeys.videoNoteBubble,
  ChatIds.attachVideoNote: ChatKeys.attachVideoNote,
  ChatIds.scheduledBanner: ChatKeys.scheduledBanner,
  ChatIds.scheduledManage: ChatKeys.scheduledManage,
  ChatIds.scheduledList: ChatKeys.scheduledList,
  ChatIds.scheduledEmpty: ChatKeys.scheduledEmpty,
  ChatIds.roomOptions: ChatKeys.roomOptions,
  ChatIds.menuRoomSettings: ChatKeys.menuRoomSettings,
  StartupErrorIds.title: StartupErrorKeys.title,
  StartupErrorIds.details: StartupErrorKeys.details,
  StartupErrorIds.retry: StartupErrorKeys.retry,
  StartupErrorIds.reset: StartupErrorKeys.reset,
  DialogIds.newGroupEncryptSwitch: DialogKeys.newGroupEncryptSwitch,
  DialogIds.reportConfirm: DialogKeys.reportConfirm,
  MemberListIds.ignoreUser: MemberListKeys.ignoreUser,
  MemberListIds.unignoreUser: MemberListKeys.unignoreUser,
  StoryViewerIds.storyHeader: StoryViewerKeys.storyHeader,
  StoryViewerIds.storyProgressBar: StoryViewerKeys.storyProgressBar,
  StoryViewerIds.storyDeleteButton: StoryViewerKeys.storyDeleteButton,
  StoryViewerIds.storyOverlayText: StoryViewerKeys.storyOverlayText,
  StoriesBarIds.storyRing: StoriesBarKeys.storyRing,
  StoriesBarIds.addStorySlot: StoriesBarKeys.addStorySlot,
  SpacesSidebarIds.railResizeHandle: SpacesSidebarKeys.railResizeHandle,
  SpacesSidebarIds.railCollapseButton: SpacesSidebarKeys.railCollapseButton,
  AppLockIds.retryWait: AppLockKeys.retryWait,
  AppLockIds.deviceConfirm: AppLockKeys.deviceConfirm,
  AgentChatIds.agentConfirmCard: AgentChatKeys.agentConfirmCard,
  AgentChatIds.agentConfirmAddress: AgentChatKeys.agentConfirmAddress,
  AgentChatIds.agentConfirmSameName: AgentChatKeys.agentConfirmSameName,
  AgentChatIds.agentConfirmDecline: AgentChatKeys.agentConfirmDecline,
  AgentChatIds.agentConfirmSend: AgentChatKeys.agentConfirmSend,
  AgentChatIds.agentInput: AgentChatKeys.agentInput,
  AgentChatIds.agentSend: AgentChatKeys.agentSend,
  AgentChatIds.agentClear: AgentChatKeys.agentClear,
  AgentChatIds.agentNewChat: AgentChatKeys.agentNewChat,
  AgentChatIds.agentMcp: AgentChatKeys.agentMcp,
  AgentChatIds.agentConfirmText: AgentChatKeys.agentConfirmText,
  AgentChatIds.agentNoModel: AgentChatKeys.agentNoModel,
  AgentChatIds.agentChooseModel: AgentChatKeys.agentChooseModel,
  AgentChatIds.agentModelFailed: AgentChatKeys.agentModelFailed,
  AgentChatIds.agentModelFailedWhy: AgentChatKeys.agentModelFailedWhy,
  AgentChatIds.agentModelRetry: AgentChatKeys.agentModelRetry,
  AgentChatIds.agentModelChip: AgentChatKeys.agentModelChip,
  AgentChatIds.agentProviderSelect: AgentChatKeys.agentProviderSelect,
  AgentChatIds.agentModelManual: AgentChatKeys.agentModelManual,
  AgentChatIds.agentModelUse: AgentChatKeys.agentModelUse,
  AgentChatIds.agentEffortSelect: AgentChatKeys.agentEffortSelect,
  AgentChatIds.agentHubTask: AgentChatKeys.agentHubTask,
  AgentChatIds.agentHubOverview: AgentChatKeys.agentHubOverview,
  AgentChatIds.agentTyping: AgentChatKeys.agentTyping,
  AgentChatIds.agentModelPicker: AgentChatKeys.agentModelPicker,
  AgentChatIds.agentEffortOptionAuto: AgentChatKeys.agentEffortOptionAuto,
  AgentChatIds.agentEffortOptionLow: AgentChatKeys.agentEffortOptionLow,
  AgentChatIds.agentEffortOptionMedium: AgentChatKeys.agentEffortOptionMedium,
  AgentChatIds.agentEffortOptionHigh: AgentChatKeys.agentEffortOptionHigh,
  AgentChatIds.agentEffortOptionXhigh: AgentChatKeys.agentEffortOptionXhigh,
  AgentChatIds.agentEffortOptionMax: AgentChatKeys.agentEffortOptionMax,
  AgentChatIds.agentEmptyChat: AgentChatKeys.agentEmptyChat,
  AgentChatIds.agentBack: AgentChatKeys.agentBack,
  AgentChatIds.agentSignedOutNote: AgentChatKeys.agentSignedOutNote,
  AgentChatIds.agentStoreUnavailable: AgentChatKeys.agentStoreUnavailable,
  AgentChatIds.agentStartOver: AgentChatKeys.agentStartOver,
  AgentChatIds.agentStartOverConfirm: AgentChatKeys.agentStartOverConfirm,
  AgentChatIds.agentUserMessage: AgentChatKeys.agentUserMessage,
  AgentChatIds.agentReply: AgentChatKeys.agentReply,
  AgentChatIds.agentError: AgentChatKeys.agentError,
  AgentMcpIds.mcpCommand: AgentMcpKeys.mcpCommand,
  AgentMcpIds.mcpArgs: AgentMcpKeys.mcpArgs,
  AgentMcpIds.mcpConnect: AgentMcpKeys.mcpConnect,
  AgentMcpIds.mcpError: AgentMcpKeys.mcpError,
  AgentMcpIds.mcpResult: AgentMcpKeys.mcpResult,
  AgentMcpIds.mcpConfirmDialog: AgentMcpKeys.mcpConfirmDialog,
  AgentMcpIds.mcpConfirmYes: AgentMcpKeys.mcpConfirmYes,
  AgentMcpIds.mcpConfirmNo: AgentMcpKeys.mcpConfirmNo,
  AgentMcpIds.mcpArgsInput: AgentMcpKeys.mcpArgsInput,
  AgentMcpIds.mcpArgsOk: AgentMcpKeys.mcpArgsOk,
  LocalHomeIds.localSearch: LocalHomeKeys.localSearch,
  LocalHomeIds.localAddAccount: LocalHomeKeys.localAddAccount,
  LocalHomeIds.localAddAccountAction: LocalHomeKeys.localAddAccountAction,
  LocalHomeIds.localDirectoryNote: LocalHomeKeys.localDirectoryNote,
  LocalHomeIds.localDirectoryAddAccount: LocalHomeKeys.localDirectoryAddAccount,
  LocalHomeIds.localSettingsAddAccount: LocalHomeKeys.localSettingsAddAccount,
  LocalHomeIds.localSettingsAgent: LocalHomeKeys.localSettingsAgent,
  LocalHomeIds.localSettingsApp: LocalHomeKeys.localSettingsApp,
  LocalHomeIds.localSettingsAbout: LocalHomeKeys.localSettingsAbout,
  AccountSwitchIds.accountSwitchOpen: AccountSwitchKeys.accountSwitchOpen,
  AccountSwitchIds.accountSwitchRows: AccountSwitchKeys.accountSwitchRows,
  AccountSwitchIds.accountSwitchAddAccount: AccountSwitchKeys.accountSwitchAddAccount,
  AccountSwitchIds.accountSwitchLogout: AccountSwitchKeys.accountSwitchLogout,
  BackupIds.backupEnable: BackupKeys.backupEnable,
  BackupIds.backupKeyNote: BackupKeys.backupKeyNote,
  BackupIds.backupKeyUnsavedNote: BackupKeys.backupKeyUnsavedNote,
  BackupIds.backupShowKey: BackupKeys.backupShowKey,
  BackupIds.backupCopyKey: BackupKeys.backupCopyKey,
  BackupIds.backupKeySaved: BackupKeys.backupKeySaved,
  BackupIds.backupCheckKey: BackupKeys.backupCheckKey,
  BackupIds.backupCheckInput: BackupKeys.backupCheckInput,
  BackupIds.backupCheckConfirm: BackupKeys.backupCheckConfirm,
  BackupIds.backupCheckResult: BackupKeys.backupCheckResult,
  BackupIds.backupNewKey: BackupKeys.backupNewKey,
  BackupIds.stateTitle: BackupKeys.stateTitle,
  AgentListEntryIds.agentListEntry: AgentListEntryKeys.agentListEntry,
  AgentListEntryIds.agentListEntrySetup: AgentListEntryKeys.agentListEntrySetup,
  AgentListEntryIds.agentListUnavailable: AgentListEntryKeys.agentListUnavailable,
  AgentListEntryIds.agentListNewChat: AgentListEntryKeys.agentListNewChat,
  AgentListEntryIds.agentListDeleteConfirm: AgentListEntryKeys.agentListDeleteConfirm,
  AgentListEntryIds.agentListRename: AgentListEntryKeys.agentListRename,
  AgentListEntryIds.agentListDelete: AgentListEntryKeys.agentListDelete,
  AgentListEntryIds.agentListRenameField: AgentListEntryKeys.agentListRenameField,
  AgentListEntryIds.agentListRenameConfirm: AgentListEntryKeys.agentListRenameConfirm,
  AgentSettingsIds.agentProviderSelect: AgentSettingsKeys.agentProviderSelect,
  AgentSettingsIds.agentCustomBase: AgentSettingsKeys.agentCustomBase,
  AgentSettingsIds.agentModelField: AgentSettingsKeys.agentModelField,
  AgentSettingsIds.agentModelLoad: AgentSettingsKeys.agentModelLoad,
  AgentSettingsIds.agentEffortSelect: AgentSettingsKeys.agentEffortSelect,
  AgentSettingsIds.agentMaxTokensField: AgentSettingsKeys.agentMaxTokensField,
  AgentSettingsIds.agentAccessEmpty: AgentSettingsKeys.agentAccessEmpty,
  StoryComposerIds.storyPickCamera: StoryComposerKeys.storyPickCamera,
  StoryComposerIds.storyPickPhoto: StoryComposerKeys.storyPickPhoto,
  StoryComposerIds.storyPickVideo: StoryComposerKeys.storyPickVideo,
  StoryComposerIds.storyPreviewGesture: StoryComposerKeys.storyPreviewGesture,
  StoryComposerIds.storyCaptionField: StoryComposerKeys.storyCaptionField,
  StoryComposerIds.storyPostButton: StoryComposerKeys.storyPostButton,
  StoryComposerIds.storyChangeMedia: StoryComposerKeys.storyChangeMedia,
  AdaptiveShellIds.sidebarResizeHandle: AdaptiveShellKeys.sidebarResizeHandle,
  AdaptiveShellIds.sidebarCollapseButton: AdaptiveShellKeys.sidebarCollapseButton,
  FleetHubIds.space: FleetHubKeys.space,
  FleetHubIds.projectRoom: FleetHubKeys.projectRoom,
  FleetHubIds.agentContact: FleetHubKeys.agentContact,
  AppShellIds.root: AppShellKeys.root,
  AppShellIds.rail: AppShellKeys.rail,
  AppShellIds.railNewChat: AppShellKeys.railNewChat,
  AppShellIds.railAvatar: AppShellKeys.railAvatar,
  AppShellIds.railChats: AppShellKeys.railChats,
  AppShellIds.railHub: AppShellKeys.railHub,
  AppShellIds.railDirectory: AppShellKeys.railDirectory,
  AppShellIds.railSettings: AppShellKeys.railSettings,
  AppShellIds.tabBar: AppShellKeys.tabBar,
  AppShellIds.tabChats: AppShellKeys.tabChats,
  AppShellIds.tabHub: AppShellKeys.tabHub,
  AppShellIds.tabDirectory: AppShellKeys.tabDirectory,
  AppShellIds.tabSettings: AppShellKeys.tabSettings,
  AppShellIds.chatPane: AppShellKeys.chatPane,
  AppShellIds.chatPaneEmpty: AppShellKeys.chatPaneEmpty,
};

final Map<String, ValueKey<String> Function(String)> keyFactoriesBySemanticsId = {
  ChatlistIds.roomTooltip: ChatlistKeys.roomTooltip,
  ChatIds.urlPreviewStack: ChatKeys.urlPreviewStack,
  ChatIds.xEditVersion: (v) => ChatKeys.xEditVersion(int.parse(v)),
  ChatIds.recentFilesItem: (v) => ChatKeys.recentFilesItem(int.parse(v)),
  ChatIds.scheduledRow: ChatKeys.scheduledRow,
  ChatIds.scheduledCancel: ChatKeys.scheduledCancel,
  ChatIds.scheduledUnavailable: ChatKeys.scheduledUnavailable,
  StoryViewerIds.storyMedia: StoryViewerKeys.storyMedia,
  StoriesBarIds.storyAvatar: StoriesBarKeys.storyAvatar,
  UrlPreviewIds.preview: UrlPreviewKeys.preview,
  SpacesSidebarIds.row: SpacesSidebarKeys.row,
  SpacesSidebarIds.toggle: SpacesSidebarKeys.toggle,
  AgentChatIds.agentToolRow: (v) => AgentChatKeys.agentToolRow(int.parse(v)),
  AgentChatIds.agentToolName: (v) => AgentChatKeys.agentToolName(int.parse(v)),
  AgentChatIds.agentToolObject: (v) => AgentChatKeys.agentToolObject(int.parse(v)),
  AgentChatIds.agentToolOutcome: (v) => AgentChatKeys.agentToolOutcome(int.parse(v)),
  AgentChatIds.agentModelOption: AgentChatKeys.agentModelOption,
  AgentMcpIds.mcpTool: AgentMcpKeys.mcpTool,
  AgentListEntryIds.agentListChat: AgentListEntryKeys.agentListChat,
  AgentSettingsIds.agentKeyInput: AgentSettingsKeys.agentKeyInput,
  AgentSettingsIds.agentKeySave: AgentSettingsKeys.agentKeySave,
  AgentSettingsIds.agentKeyMasked: AgentSettingsKeys.agentKeyMasked,
  AgentSettingsIds.agentKeyRemove: AgentSettingsKeys.agentKeyRemove,
  AgentSettingsIds.agentProviderRow: AgentSettingsKeys.agentProviderRow,
  AgentSettingsIds.agentProviderActive: AgentSettingsKeys.agentProviderActive,
  AgentSettingsIds.agentAccessRoom: AgentSettingsKeys.agentAccessRoom,
  AgentSettingsIds.agentAccessRevoke: AgentSettingsKeys.agentAccessRevoke,
  HubOverviewIds.resourcesKind: HubOverviewKeys.resourcesKind,
  HubOverviewIds.resourcesRow: HubOverviewKeys.resourcesRow,
  HubOverviewIds.resourcesDepth: HubOverviewKeys.resourcesDepth,
  HubOverviewIds.resource: HubOverviewKeys.resource,
  HubOverviewIds.cardStatus: HubOverviewKeys.cardStatus,
  HubOverviewIds.cardMark: HubOverviewKeys.cardMark,
  HubOverviewIds.cardPriority: HubOverviewKeys.cardPriority,
  HubOverviewIds.cardAssignee: HubOverviewKeys.cardAssignee,
  HubOverviewIds.cardUpdated: HubOverviewKeys.cardUpdated,
};
