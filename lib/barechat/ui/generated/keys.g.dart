// GENERATED — do not edit, run python3 scripts/gen_schema.py
//
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter/foundation.dart' show ValueKey;

abstract final class LoginIds {
  static const homeserver = 'login.homeserver';
  static const username = 'login.username';
  static const password = 'login.password';
  static const signIn = 'login.sign-in';
  static const forgotPassword = 'login.forgot-password';
  static const register = 'login.register';
  static const error = 'login.error';
  static const logo = 'login.logo';
  static const addAccountClose = 'login.add-account-close';
  static const continueWithoutAccount = 'login.continue-without-account';
  static const addAccountNote = 'login.add-account-note';
  static const signInFocusRing = 'login.sign-in-focus-ring';
  static const connectionNote = 'login.connection-note';
  static const connectionWarning = 'login.connection-warning';
  static const wideForm = 'login.wide-form';
}

abstract final class LoginKeys {
  static const homeserver = ValueKey<String>('login_homeserver_field');
  static const username = ValueKey<String>('login_username_field');
  static const password = ValueKey<String>('login_password_field');
  static const signIn = ValueKey<String>('login_sign_in_button');
  static const logo = ValueKey<String>('login_logo');
  static const addAccountClose = ValueKey<String>('login_add_account_close');
  static const continueWithoutAccount =
      ValueKey<String>('login_continue_without_account');
  static const addAccountNote = ValueKey<String>('login_add_account_note');
  static const signInFocusRing = ValueKey<String>('login_sign_in_focus_ring');
  static const connectionNote = ValueKey<String>('login_connection_note');
  static const connectionWarning = ValueKey<String>('login_connection_warning');
  static const wideForm = ValueKey<String>('login_wide_form');
}

abstract final class UserSettingsIds {
  static const switchAccount = 'user-settings.switch-account';
  static const loadingProfile = 'user-settings.loading-profile';
  static const serverUnavailable = 'user-settings.server-unavailable';
  static const customFieldsTimedOut = 'user-settings.custom-fields-timed-out';
  static const dangerZone = 'user-settings.danger-zone';
  static const appSettings = 'user-settings.app-settings';
  static const whatsNew = 'user-settings.whats-new';
  static const exportSession = 'user-settings.export-session';
  static const exportExplanation = 'user-settings.export-explanation';
  static const exportError = 'user-settings.export-error';
  static const exportSubmit = 'user-settings.export-submit';
}

abstract final class UserSettingsKeys {
  static const loadingProfile =
      ValueKey<String>('user_settings_loading_profile');
  static const serverUnavailable =
      ValueKey<String>('user_settings_server_unavailable');
  static const customFieldsTimedOut =
      ValueKey<String>('user_settings_custom_fields_timed_out');
  static const dangerZone = ValueKey<String>('user_settings_danger_zone');
  static const appSettings = ValueKey<String>('app_settings_button');
  static const exportSession = ValueKey<String>('user_settings_export_session');
  static const exportExplanation =
      ValueKey<String>('user_settings_export_explanation');
  static const exportError = ValueKey<String>('user_settings_export_error');
  static const exportSubmit = ValueKey<String>('user_settings_export_submit');
}

abstract final class ChatlistIds {
  static const roomTooltip = 'chatlist.room-tooltip';
  static const bcChatListItemHighlightContainer =
      'chatlist.bc-chat-list-item-highlight-container';
  static const chatListItemDisambiguator =
      'chatlist.chat-list-item-disambiguator';
  static const moreFilters = 'chatlist.more-filters';
  static const favouritesSectionHeader = 'chatlist.favourites-section-header';
  static const inactiveSectionHeader = 'chatlist.inactive-section-header';
  static const popupRoomOptions = 'chatlist.popup-room-options';
  static const menuJoinRoom = 'chatlist.menu-join-room';
  static const menuNewDm = 'chatlist.menu-new-dm';
  static const menuNewGroup = 'chatlist.menu-new-group';
  static const menuNewSpace = 'chatlist.menu-new-space';
  static const menuHideEmpty = 'chatlist.menu-hide-empty';
  static const menuManualOrder = 'chatlist.menu-manual-order';
  static const roomPreview = 'chatlist.room-preview';
  static const roomName = 'chatlist.room-name';
  static const roomRow = 'chatlist.room-row';
  static const menuLogout = 'chatlist.menu-logout';
  static const menuLogoutDevices = 'chatlist.menu-logout-devices';
  static const syncStatus = 'chatlist.sync-status';
  static const searchField = 'chatlist.search-field';
  static const searchSummary = 'chatlist.search-summary';
}

abstract final class ChatlistKeys {
  static ValueKey<String> roomTooltip(String roomId) =>
      ValueKey<String>('tt_$roomId');
  static const bcChatListItemHighlightContainer =
      ValueKey<String>('bc_chat_list_item_highlight_container');
  static const chatListItemDisambiguator =
      ValueKey<String>('chat_list_item_disambiguator');
  static const moreFilters = ValueKey<String>('chat_list_more_filters');
  static const favouritesSectionHeader =
      ValueKey<String>('favourites_section_header');
  static const inactiveSectionHeader =
      ValueKey<String>('inactive_section_header');
  static const popupRoomOptions =
      ValueKey<String>('chatlist_popup_room_options');
  static const menuJoinRoom = ValueKey<String>('chatlist_menu_join_room');
  static const menuNewDm = ValueKey<String>('chatlist_menu_new_dm');
  static const menuNewGroup = ValueKey<String>('chatlist_menu_new_group');
  static const menuNewSpace = ValueKey<String>('chatlist_menu_new_space');
  static const menuHideEmpty = ValueKey<String>('chatlist_menu_hide_empty');
  static const menuManualOrder = ValueKey<String>('chatlist_menu_manual_order');
  static const roomPreview = ValueKey<String>('chat_list_room_preview');
  static const roomName = ValueKey<String>('chat_list_room_name');
  static const menuLogout = ValueKey<String>('chatlist_menu_logout');
  static const menuLogoutDevices =
      ValueKey<String>('chatlist_menu_logout_devices');
  static const searchField = ValueKey<String>('chat_list_search_field');
  static const searchSummary = ValueKey<String>('chat_list_search_summary');
}

abstract final class SettingsNavIds {
  static const section = 'settings-nav.section';
}

abstract final class AppSettingsIds {
  static const agentSettingsTile = 'app-settings.agent-settings-tile';
  static const agentMcpTile = 'app-settings.agent-mcp-tile';
  static const back = 'app-settings.back';
  static const clearRecentEmoji = 'app-settings.clear-recent-emoji';
  static const clearRecentStickers = 'app-settings.clear-recent-stickers';
  static const about = 'app-settings.about';
  static const sourceCode = 'app-settings.source-code';
  static const bugReport = 'app-settings.bug-report';
  static const website = 'app-settings.website';
  static const stringRow = 'app-settings.string-row';
  static const editStringField = 'app-settings.edit-string-field';
  static const editCancel = 'app-settings.edit-cancel';
  static const editSave = 'app-settings.edit-save';
}

abstract final class AppSettingsKeys {
  static const agentSettingsTile = ValueKey<String>('agent_settings_tile');
  static const agentMcpTile = ValueKey<String>('agent_mcp_tile');
}

abstract final class MediaSettingsIds {
  static const mediaArchiveTile = 'media-settings.media-archive-tile';
  static const mediaArchiveDelete = 'media-settings.media-archive-delete';
  static const autoLoadImages = 'media-settings.auto-load-images';
  static const linkPreviews = 'media-settings.link-previews';
  static const showCaptions = 'media-settings.show-captions';
  static const clearMediaCache = 'media-settings.clear-media-cache';
  static const deleteDialogCancel = 'media-settings.delete-dialog-cancel';
  static const deleteDialogConfirm = 'media-settings.delete-dialog-confirm';
  static const fontSizeSlider = 'media-settings.font-size-slider';
  static const stickerSizeSlider = 'media-settings.sticker-size-slider';
  static const previewLinesSlider = 'media-settings.preview-lines-slider';
  static const bubbleRadiusSlider = 'media-settings.bubble-radius-slider';
}

abstract final class MediaSettingsKeys {
  static const mediaArchiveTile = ValueKey<String>('media-archive-tile');
  static const mediaArchiveDelete = ValueKey<String>('media-archive-delete');
}

abstract final class RoomSettingsIds {
  static const autoSaveMedia = 'room-settings.auto-save-media';
  static const back = 'room-settings.back';
  static const changeAvatar = 'room-settings.change-avatar';
  static const memberSearch = 'room-settings.member-search';
  static const inviteMember = 'room-settings.invite-member';
  static const isDirect = 'room-settings.is-direct';
  static const mentionsOnly = 'room-settings.mentions-only';
  static const muted = 'room-settings.muted';
  static const enableEncryption = 'room-settings.enable-encryption';
  static const resetEncryptionKeys = 'room-settings.reset-encryption-keys';
  static const clearLocalCache = 'room-settings.clear-local-cache';
  static const clearAllMessages = 'room-settings.clear-all-messages';
  static const leaveRoom = 'room-settings.leave-room';
  static const forgetRoom = 'room-settings.forget-room';
  static const confirmField = 'room-settings.confirm-field';
  static const confirmCancel = 'room-settings.confirm-cancel';
  static const confirmClear = 'room-settings.confirm-clear';
  static const nameField = 'room-settings.name-field';
  static const topicField = 'room-settings.topic-field';
  static const copyRoomName = 'room-settings.copy-room-name';
  static const copyRoomId = 'room-settings.copy-room-id';
  static const copyTopic = 'room-settings.copy-topic';
  static const saveNameTopic = 'room-settings.save-name-topic';
  static const aclAdd = 'room-settings.acl-add';
}

abstract final class RoomSettingsKeys {
  static const autoSaveMedia =
      ValueKey<String>('room_settings_auto_save_media');
}

abstract final class ChatIds {
  static const roomUnavailable = 'chat.room-unavailable';
  static const chatBack = 'chat.chat-back';
  static const encryptionStrip = 'chat.encryption-strip';
  static const checkKeys = 'chat.check-keys';
  static const messageList = 'chat.message-list';
  static const stickyDay = 'chat.sticky-day';
  static const messageBubble = 'chat.message-bubble';
  static const serviceLine = 'chat.service-line';
  static const encryptionDivider = 'chat.encryption-divider';
  static const unencryptedMark = 'chat.unencrypted-mark';
  static const quickReaction = 'chat.quick-reaction';
  static const hoverReply = 'chat.hover-reply';
  static const hoverSelect = 'chat.hover-select';
  static const reactionChip = 'chat.reaction-chip';
  static const messageRetry = 'chat.message-retry';
  static const messageRetryWords = 'chat.message-retry-words';
  static const urlPreviewStack = 'chat.url-preview-stack';
  static const xEditVersion = 'chat.x-edit-version';
  static const bcTimestampText = 'chat.bc-timestamp-text';
  static const chatHeaderRoomName = 'chat.chat-header-room-name';
  static const chatHeaderSubtitle = 'chat.chat-header-subtitle';
  static const chatComposerAttachFile = 'chat.chat-composer-attach-file';
  static const attachSheetCamera = 'chat.attach-sheet-camera';
  static const attachSheetPhotos = 'chat.attach-sheet-photos';
  static const attachSheetFiles = 'chat.attach-sheet-files';
  static const attachSheetLocation = 'chat.attach-sheet-location';
  static const attachSheetLiveLocation = 'chat.attach-sheet-live-location';
  static const attachSheetGif = 'chat.attach-sheet-gif';
  static const attachSheetScheduleSend = 'chat.attach-sheet-schedule-send';
  static const recentFilesBrowse = 'chat.recent-files-browse';
  static const recentFilesItem = 'chat.recent-files-item';
  static const chatComposerEmojiEntry = 'chat.chat-composer-emoji-entry';
  static const chatComposerFormatting = 'chat.chat-composer-formatting';
  static const composerSelfDestruct = 'chat.composer-self-destruct';
  static const selfDestructOff = 'chat.self-destruct-off';
  static const attachmentEdit = 'chat.attachment-edit';
  static const attachmentRemove = 'chat.attachment-remove';
  static const replyCancel = 'chat.reply-cancel';
  static const chatComposerField = 'chat.chat-composer-field';
  static const chatComposerEmojiStickers = 'chat.chat-composer-emoji-stickers';
  static const chatComposerStickerEntry = 'chat.chat-composer-sticker-entry';
  static const chatSendButton = 'chat.chat-send-button';
  static const removeMetadataToggle = 'chat.remove-metadata-toggle';
  static const timelineBox = 'chat.timeline-box';
  static const xEditHistoryDialog = 'chat.x-edit-history-dialog';
  static const xEditHistoryOpen = 'chat.x-edit-history-open';
  static const chatMenuEdit = 'chat.chat-menu-edit';
  static const chatMenuDelete = 'chat.chat-menu-delete';
  static const chatMenuReport = 'chat.chat-menu-report';
  static const chatDeleteConfirm = 'chat.chat-delete-confirm';
  static const xTickDeleted = 'chat.x-tick-deleted';
  static const xTickDelivered = 'chat.x-tick-delivered';
  static const xTickRead = 'chat.x-tick-read';
  static const xTickSent = 'chat.x-tick-sent';
  static const cancelUpload = 'chat.cancel-upload';
  static const uploadingIndicator = 'chat.uploading-indicator';
  static const preparingFiles = 'chat.preparing-files';
  static const cancelPreparingFiles = 'chat.cancel-preparing-files';
  static const videoNoteBubble = 'chat.video-note-bubble';
  static const attachVideoNote = 'chat.attach-video-note';
  static const scheduledBanner = 'chat.scheduled-banner';
  static const scheduledManage = 'chat.scheduled-manage';
  static const scheduledList = 'chat.scheduled-list';
  static const scheduledRow = 'chat.scheduled-row';
  static const scheduledCancel = 'chat.scheduled-cancel';
  static const scheduledUnavailable = 'chat.scheduled-unavailable';
  static const scheduledEmpty = 'chat.scheduled-empty';
  static const roomOptions = 'chat.room-options';
  static const menuRoomSettings = 'chat.menu-room-settings';
}

abstract final class ChatKeys {
  static const chatBack = ValueKey<String>('chat_back');
  static const encryptionStrip = ValueKey<String>('encryption_strip');
  static const checkKeys = ValueKey<String>('check_keys');
  static const messageRetryWords = ValueKey<String>('message_retry_words');
  static ValueKey<String> urlPreviewStack(String url) =>
      ValueKey<String>('bc-url-preview-stack-$url');
  static ValueKey<String> xEditVersion(int index) =>
      ValueKey<String>('x_edit_version_$index');
  static const bcTimestampText = ValueKey<String>('bc-timestamp-text');
  static const chatHeaderRoomName = ValueKey<String>('chatHeaderRoomName');
  static const chatHeaderSubtitle = ValueKey<String>('chatHeaderSubtitle');
  static const chatComposerAttachFile =
      ValueKey<String>('chat_composer_attach_file');
  static const attachSheetCamera = ValueKey<String>('attach_sheet_camera');
  static const attachSheetPhotos = ValueKey<String>('attach_sheet_photos');
  static const attachSheetFiles = ValueKey<String>('attach_sheet_files');
  static const attachSheetLocation = ValueKey<String>('attach_sheet_location');
  static const attachSheetLiveLocation =
      ValueKey<String>('attach_sheet_live_location');
  static const attachSheetGif = ValueKey<String>('attach_sheet_gif');
  static const attachSheetScheduleSend =
      ValueKey<String>('attach_sheet_schedule_send');
  static const recentFilesBrowse = ValueKey<String>('recent_files_browse');
  static ValueKey<String> recentFilesItem(int index) =>
      ValueKey<String>('recent_files_item_$index');
  static const chatComposerEmojiEntry =
      ValueKey<String>('chat_composer_emoji_entry');
  static const chatComposerField = ValueKey<String>('chat_composer_field');
  static const chatComposerStickerEntry =
      ValueKey<String>('chat_composer_sticker_entry');
  static const chatSendButton = ValueKey<String>('chat_send_button');
  static const removeMetadataToggle =
      ValueKey<String>('remove-metadata-toggle');
  static const timelineBox = ValueKey<String>('timelineBox');
  static const xEditHistoryDialog = ValueKey<String>('x_edit_history_dialog');
  static const xEditHistoryOpen = ValueKey<String>('x_edit_history_open');
  static const chatMenuEdit = ValueKey<String>('chat_menu_edit');
  static const chatMenuDelete = ValueKey<String>('chat_menu_delete');
  static const chatMenuReport = ValueKey<String>('chat_menu_report');
  static const chatDeleteConfirm = ValueKey<String>('chat_delete_confirm');
  static const xTickDeleted = ValueKey<String>('x_tick_deleted');
  static const xTickDelivered = ValueKey<String>('x_tick_delivered');
  static const xTickRead = ValueKey<String>('x_tick_read');
  static const xTickSent = ValueKey<String>('x_tick_sent');
  static const cancelUpload = ValueKey<String>('cancel_upload');
  static const uploadingIndicator =
      ValueKey<String>('chat_uploading_indicator');
  static const preparingFiles = ValueKey<String>('preparing_files');
  static const cancelPreparingFiles =
      ValueKey<String>('cancel_preparing_files');
  static const videoNoteBubble = ValueKey<String>('video_note_bubble');
  static const attachVideoNote = ValueKey<String>('attach_video_note');
  static const scheduledBanner = ValueKey<String>('scheduled_banner');
  static const scheduledManage = ValueKey<String>('scheduled_manage');
  static const scheduledList = ValueKey<String>('scheduled_list');
  static ValueKey<String> scheduledRow(String id) =>
      ValueKey<String>('scheduled_row_$id');
  static ValueKey<String> scheduledCancel(String id) =>
      ValueKey<String>('scheduled_cancel_$id');
  static ValueKey<String> scheduledUnavailable(String account) =>
      ValueKey<String>('scheduled_unavailable_$account');
  static const scheduledEmpty = ValueKey<String>('scheduled_empty');
  static const roomOptions = ValueKey<String>('chat_room_options');
  static const menuRoomSettings = ValueKey<String>('chat_menu_room_settings');
}

abstract final class StickerManagerIds {
  static const importPack = 'sticker-manager.import-pack';
  static const importPhotos = 'sticker-manager.import-photos';
  static const stickerTile = 'sticker-manager.sticker-tile';
}

abstract final class StartupErrorIds {
  static const title = 'startup-error.title';
  static const details = 'startup-error.details';
  static const retry = 'startup-error.retry';
  static const reset = 'startup-error.reset';
  static const resetUnsent = 'startup-error.reset-unsent';
}

abstract final class StartupErrorKeys {
  static const title = ValueKey<String>('startup_error_title');
  static const details = ValueKey<String>('startup_error_details');
  static const retry = ValueKey<String>('startup_error_retry_button');
  static const reset = ValueKey<String>('startup_error_reset_button');
}

abstract final class DialogIds {
  static const confirm = 'dialog.confirm';
  static const linkAnswer = 'dialog.link-answer';
  static const linkUserMessage = 'dialog.link-user-message';
  static const signingOut = 'dialog.signing-out';
  static const cancel = 'dialog.cancel';
  static const close = 'dialog.close';
  static const recoveryClose = 'dialog.recovery-close';
  static const secretCopy = 'dialog.secret-copy';
  static const newGroupEncryptSwitch = 'dialog.new-group-encrypt-switch';
  static const reportReasonField = 'dialog.report-reason-field';
  static const reportConfirm = 'dialog.report-confirm';
}

abstract final class DialogKeys {
  static const newGroupEncryptSwitch =
      ValueKey<String>('newGroupEncryptSwitch');
  static const reportConfirm = ValueKey<String>('dialog_report_confirm');
}

abstract final class MemberListIds {
  static const memberRow = 'member-list.member-row';
  static const ignoreUser = 'member-list.ignore-user';
  static const unignoreUser = 'member-list.unignore-user';
  static const setNickname = 'member-list.set-nickname';
  static const removeMember = 'member-list.remove-member';
  static const unbanMember = 'member-list.unban-member';
}

abstract final class MemberListKeys {
  static const ignoreUser = ValueKey<String>('member_list_ignore_user');
  static const unignoreUser = ValueKey<String>('member_list_unignore_user');
}

abstract final class WhatsNewIds {
  static const notes = 'whats-new.notes';
  static const note = 'whats-new.note';
  static const close = 'whats-new.close';
}

abstract final class StoryViewerIds {
  static const storyMedia = 'story-viewer.story-media';
  static const storyHeader = 'story-viewer.story-header';
  static const storyProgressBar = 'story-viewer.story-progress-bar';
  static const storyDeleteButton = 'story-viewer.story-delete-button';
  static const storyOverlayText = 'story-viewer.story-overlay-text';
}

abstract final class StoryViewerKeys {
  static ValueKey<String> storyMedia(String eventId) =>
      ValueKey<String>('story-media-$eventId');
  static const storyHeader = ValueKey<String>('story-header');
  static const storyProgressBar = ValueKey<String>('story-progress-bar');
  static const storyDeleteButton = ValueKey<String>('story-delete-button');
  static const storyOverlayText = ValueKey<String>('story-overlay-text');
}

abstract final class StoriesBarIds {
  static const storyAvatar = 'stories-bar.story-avatar';
  static const storyRing = 'stories-bar.story-ring';
  static const addStorySlot = 'stories-bar.add-story-slot';
}

abstract final class StoriesBarKeys {
  static ValueKey<String> storyAvatar(String roomId) =>
      ValueKey<String>('story-avatar-$roomId');
  static const storyRing = ValueKey<String>('story-ring');
  static const addStorySlot = ValueKey<String>('add-story-slot');
}

abstract final class UrlPreviewIds {
  static const preview = 'url-preview.preview';
}

abstract final class UrlPreviewKeys {
  static ValueKey<String> preview(String url) =>
      ValueKey<String>('bc-url-preview-$url');
}

abstract final class SpacesSidebarIds {
  static const row = 'spaces-sidebar.row';
  static const toggle = 'spaces-sidebar.toggle';
  static const railResizeHandle = 'spaces-sidebar.rail-resize-handle';
  static const railCollapseButton = 'spaces-sidebar.rail-collapse-button';
}

abstract final class SpacesSidebarKeys {
  static ValueKey<String> row(String roomId) =>
      ValueKey<String>('spaces-sidebar-row-$roomId');
  static ValueKey<String> toggle(String roomId) =>
      ValueKey<String>('spaces-sidebar-toggle-$roomId');
  static const railResizeHandle = ValueKey<String>('spaces-rail-resize-handle');
  static const railCollapseButton =
      ValueKey<String>('spaces-rail-collapse-button');
}

abstract final class AppLockIds {
  static const retryWait = 'app-lock.retry-wait';
  static const deviceConfirm = 'app-lock.device-confirm';
}

abstract final class AppLockKeys {
  static const retryWait = ValueKey<String>('app_lock_retry_wait');
  static const deviceConfirm = ValueKey<String>('app_lock_device_confirm');
}

abstract final class AgentChatIds {
  static const agentToolRow = 'agent-chat.agent-tool-row';
  static const agentToolName = 'agent-chat.agent-tool-name';
  static const agentToolObject = 'agent-chat.agent-tool-object';
  static const agentToolOutcome = 'agent-chat.agent-tool-outcome';
  static const agentConfirmCard = 'agent-chat.agent-confirm-card';
  static const agentConfirmAddress = 'agent-chat.agent-confirm-address';
  static const agentConfirmSameName = 'agent-chat.agent-confirm-same-name';
  static const agentConfirmDecline = 'agent-chat.agent-confirm-decline';
  static const agentConfirmSend = 'agent-chat.agent-confirm-send';
  static const agentInput = 'agent-chat.agent-input';
  static const agentSend = 'agent-chat.agent-send';
  static const agentClear = 'agent-chat.agent-clear';
  static const agentNewChat = 'agent-chat.agent-new-chat';
  static const agentMcp = 'agent-chat.agent-mcp';
  static const agentConfirmText = 'agent-chat.agent-confirm-text';
  static const agentNoModel = 'agent-chat.agent-no-model';
  static const agentChooseModel = 'agent-chat.agent-choose-model';
  static const agentModelFailed = 'agent-chat.agent-model-failed';
  static const agentModelFailedWhy = 'agent-chat.agent-model-failed-why';
  static const agentModelRetry = 'agent-chat.agent-model-retry';
  static const agentModelChip = 'agent-chat.agent-model-chip';
  static const agentProviderSelect = 'agent-chat.agent-provider-select';
  static const agentModelOption = 'agent-chat.agent-model-option';
  static const agentModelManual = 'agent-chat.agent-model-manual';
  static const agentModelUse = 'agent-chat.agent-model-use';
  static const agentEffortSelect = 'agent-chat.agent-effort-select';
  static const agentHubTask = 'agent-chat.agent-hub-task';
  static const agentHubTaskError = 'agent-chat.agent-hub-task-error';
  static const agentHubTaskDetails = 'agent-chat.agent-hub-task-details';
  static const agentHubOverview = 'agent-chat.agent-hub-overview';
  static const agentTyping = 'agent-chat.agent-typing';
  static const agentModelPicker = 'agent-chat.agent-model-picker';
  static const agentEffortOptionAuto = 'agent-chat.agent-effort-option-auto';
  static const agentEffortOptionLow = 'agent-chat.agent-effort-option-low';
  static const agentEffortOptionMedium =
      'agent-chat.agent-effort-option-medium';
  static const agentEffortOptionHigh = 'agent-chat.agent-effort-option-high';
  static const agentEffortOptionXhigh = 'agent-chat.agent-effort-option-xhigh';
  static const agentEffortOptionMax = 'agent-chat.agent-effort-option-max';
  static const agentEmptyChat = 'agent-chat.agent-empty-chat';
  static const agentBack = 'agent-chat.agent-back';
  static const agentSignedOutNote = 'agent-chat.agent-signed-out-note';
  static const agentStoreUnavailable = 'agent-chat.agent-store-unavailable';
  static const agentStartOver = 'agent-chat.agent-start-over';
  static const agentStartOverConfirm = 'agent-chat.agent-start-over-confirm';
  static const agentUserMessage = 'agent-chat.agent-user-message';
  static const agentReply = 'agent-chat.agent-reply';
  static const agentError = 'agent-chat.agent-error';
}

abstract final class AgentChatKeys {
  static ValueKey<String> agentToolRow(int step) =>
      ValueKey<String>('agent_tool_row_$step');
  static ValueKey<String> agentToolName(int step) =>
      ValueKey<String>('agent_tool_name_$step');
  static ValueKey<String> agentToolObject(int step) =>
      ValueKey<String>('agent_tool_object_$step');
  static ValueKey<String> agentToolOutcome(int step) =>
      ValueKey<String>('agent_tool_outcome_$step');
  static const agentConfirmCard = ValueKey<String>('agent_confirm_card');
  static const agentConfirmAddress = ValueKey<String>('agent_confirm_address');
  static const agentConfirmSameName =
      ValueKey<String>('agent_confirm_same_name');
  static const agentConfirmDecline = ValueKey<String>('agent_confirm_decline');
  static const agentConfirmSend = ValueKey<String>('agent_confirm_send');
  static const agentInput = ValueKey<String>('agent_input');
  static const agentSend = ValueKey<String>('agent_send');
  static const agentClear = ValueKey<String>('agent_clear');
  static const agentNewChat = ValueKey<String>('agent_new_chat');
  static const agentMcp = ValueKey<String>('agent_mcp');
  static const agentConfirmText = ValueKey<String>('agent_confirm_text');
  static const agentNoModel = ValueKey<String>('agent_no_model');
  static const agentChooseModel = ValueKey<String>('agent_choose_model');
  static const agentModelFailed = ValueKey<String>('agent_model_failed');
  static const agentModelFailedWhy = ValueKey<String>('agent_model_failed_why');
  static const agentModelRetry = ValueKey<String>('agent_model_retry');
  static const agentModelChip = ValueKey<String>('agent_model_chip');
  static const agentProviderSelect =
      ValueKey<String>('agent_chat_provider_select');
  static ValueKey<String> agentModelOption(String model) =>
      ValueKey<String>('agent_model_option_$model');
  static const agentModelManual = ValueKey<String>('agent_model_manual');
  static const agentModelUse = ValueKey<String>('agent_model_use');
  static const agentEffortSelect = ValueKey<String>('agent_effort_select');
  static const agentHubTask = ValueKey<String>('agent_hub_task');
  static const agentHubOverview = ValueKey<String>('agent_hub_overview');
  static const agentTyping = ValueKey<String>('agent_typing');
  static const agentModelPicker = ValueKey<String>('agent_model_picker');
  static const agentEffortOptionAuto =
      ValueKey<String>('agent_effort_option_auto');
  static const agentEffortOptionLow =
      ValueKey<String>('agent_effort_option_low');
  static const agentEffortOptionMedium =
      ValueKey<String>('agent_effort_option_medium');
  static const agentEffortOptionHigh =
      ValueKey<String>('agent_effort_option_high');
  static const agentEffortOptionXhigh =
      ValueKey<String>('agent_effort_option_xhigh');
  static const agentEffortOptionMax =
      ValueKey<String>('agent_effort_option_max');
  static const agentEmptyChat = ValueKey<String>('agent_empty_chat');
  static const agentBack = ValueKey<String>('agent_back');
  static const agentSignedOutNote = ValueKey<String>('agent_signed_out_note');
  static const agentStoreUnavailable =
      ValueKey<String>('agent_store_unavailable');
  static const agentStartOver = ValueKey<String>('agent_start_over');
  static const agentStartOverConfirm =
      ValueKey<String>('agent_start_over_confirm');
  static const agentUserMessage = ValueKey<String>('agent_user_message');
  static const agentReply = ValueKey<String>('agent_reply');
  static const agentError = ValueKey<String>('agent_error');
}

abstract final class AgentMcpIds {
  static const mcpCommand = 'agent-mcp.mcp-command';
  static const mcpArgs = 'agent-mcp.mcp-args';
  static const mcpConnect = 'agent-mcp.mcp-connect';
  static const mcpError = 'agent-mcp.mcp-error';
  static const mcpResult = 'agent-mcp.mcp-result';
  static const mcpConfirmDialog = 'agent-mcp.mcp-confirm-dialog';
  static const mcpConfirmYes = 'agent-mcp.mcp-confirm-yes';
  static const mcpConfirmNo = 'agent-mcp.mcp-confirm-no';
  static const mcpArgsInput = 'agent-mcp.mcp-args-input';
  static const mcpArgsOk = 'agent-mcp.mcp-args-ok';
  static const mcpTool = 'agent-mcp.mcp-tool';
}

abstract final class AgentMcpKeys {
  static const mcpCommand = ValueKey<String>('mcp_command');
  static const mcpArgs = ValueKey<String>('mcp_args');
  static const mcpConnect = ValueKey<String>('mcp_connect');
  static const mcpError = ValueKey<String>('mcp_error');
  static const mcpResult = ValueKey<String>('mcp_result');
  static const mcpConfirmDialog = ValueKey<String>('mcp_confirm_dialog');
  static const mcpConfirmYes = ValueKey<String>('mcp_confirm_yes');
  static const mcpConfirmNo = ValueKey<String>('mcp_confirm_no');
  static const mcpArgsInput = ValueKey<String>('mcp_args_input');
  static const mcpArgsOk = ValueKey<String>('mcp_args_ok');
  static ValueKey<String> mcpTool(String toolName) =>
      ValueKey<String>('mcp_tool_$toolName');
}

abstract final class LocalHomeIds {
  static const localSearch = 'local-home.local-search';
  static const localAddAccount = 'local-home.local-add-account';
  static const localAddAccountAction = 'local-home.local-add-account-action';
  static const localDirectoryNote = 'local-home.local-directory-note';
  static const localDirectoryAddAccount =
      'local-home.local-directory-add-account';
  static const localSettingsAddAccount =
      'local-home.local-settings-add-account';
  static const localSettingsAgent = 'local-home.local-settings-agent';
  static const localSettingsApp = 'local-home.local-settings-app';
  static const localSettingsAbout = 'local-home.local-settings-about';
}

abstract final class LocalHomeKeys {
  static const localSearch = ValueKey<String>('local_search');
  static const localAddAccount = ValueKey<String>('local_add_account');
  static const localAddAccountAction =
      ValueKey<String>('local_add_account_action');
  static const localDirectoryNote = ValueKey<String>('local_directory_note');
  static const localDirectoryAddAccount =
      ValueKey<String>('local_directory_add_account');
  static const localSettingsAddAccount =
      ValueKey<String>('local_settings_add_account');
  static const localSettingsAgent = ValueKey<String>('local_settings_agent');
  static const localSettingsApp = ValueKey<String>('local_settings_app');
  static const localSettingsAbout = ValueKey<String>('local_settings_about');
}

abstract final class AccountSwitchIds {
  static const accountSwitchOpen = 'account-switch.account-switch-open';
  static const accountSwitchRows = 'account-switch.account-switch-rows';
  static const accountSwitchAddAccount =
      'account-switch.account-switch-add-account';
  static const accountSwitchLogout = 'account-switch.account-switch-logout';
}

abstract final class AccountSwitchKeys {
  static const accountSwitchOpen = ValueKey<String>('account_switch_open');
  static const accountSwitchRows = ValueKey<String>('account_switch_rows');
  static const accountSwitchAddAccount =
      ValueKey<String>('account_switch_add_account');
  static const accountSwitchLogout = ValueKey<String>('account_switch_logout');
}

abstract final class BackupIds {
  static const backupEnable = 'backup.backup-enable';
  static const backupKeyNote = 'backup.backup-key-note';
  static const backupKeyUnsavedNote = 'backup.backup-key-unsaved-note';
  static const backupShowKey = 'backup.backup-show-key';
  static const backupCopyKey = 'backup.backup-copy-key';
  static const backupKeySaved = 'backup.backup-key-saved';
  static const backupCheckKey = 'backup.backup-check-key';
  static const backupCheckInput = 'backup.backup-check-input';
  static const backupCheckConfirm = 'backup.backup-check-confirm';
  static const backupCheckResult = 'backup.backup-check-result';
  static const backupNewKey = 'backup.backup-new-key';
  static const stateTitle = 'backup.state-title';
}

abstract final class BackupKeys {
  static const backupEnable = ValueKey<String>('backup_enable');
  static const backupKeyNote = ValueKey<String>('backup_key_note');
  static const backupKeyUnsavedNote =
      ValueKey<String>('backup_key_unsaved_note');
  static const backupShowKey = ValueKey<String>('backup_show_key');
  static const backupCopyKey = ValueKey<String>('backup_copy_key');
  static const backupKeySaved = ValueKey<String>('backup_key_saved');
  static const backupCheckKey = ValueKey<String>('backup_check_key');
  static const backupCheckInput = ValueKey<String>('backup_check_input');
  static const backupCheckConfirm = ValueKey<String>('backup_check_confirm');
  static const backupCheckResult = ValueKey<String>('backup_check_result');
  static const backupNewKey = ValueKey<String>('backup_new_key');
  static const stateTitle = ValueKey<String>('backup_state_title');
}

abstract final class AgentListEntryIds {
  static const agentListEntry = 'agent-list-entry.agent-list-entry';
  static const agentListEntrySetup = 'agent-list-entry.agent-list-entry-setup';
  static const agentListUnavailable = 'agent-list-entry.agent-list-unavailable';
  static const agentListChat = 'agent-list-entry.agent-list-chat';
  static const agentListNewChat = 'agent-list-entry.agent-list-new-chat';
  static const agentListDeleteConfirm =
      'agent-list-entry.agent-list-delete-confirm';
  static const agentListRename = 'agent-list-entry.agent-list-rename';
  static const agentListDelete = 'agent-list-entry.agent-list-delete';
  static const agentListRenameField =
      'agent-list-entry.agent-list-rename-field';
  static const agentListRenameConfirm =
      'agent-list-entry.agent-list-rename-confirm';
}

abstract final class AgentListEntryKeys {
  static const agentListEntry = ValueKey<String>('agent_list_entry');
  static const agentListEntrySetup = ValueKey<String>('agent_list_entry_setup');
  static const agentListUnavailable =
      ValueKey<String>('agent_list_unavailable');
  static ValueKey<String> agentListChat(String chatId) =>
      ValueKey<String>('agent_list_chat_$chatId');
  static const agentListNewChat = ValueKey<String>('agent_list_new_chat');
  static const agentListDeleteConfirm =
      ValueKey<String>('agent_list_delete_confirm');
  static const agentListRename = ValueKey<String>('agent_list_rename');
  static const agentListDelete = ValueKey<String>('agent_list_delete');
  static const agentListRenameField =
      ValueKey<String>('agent_list_rename_field');
  static const agentListRenameConfirm =
      ValueKey<String>('agent_list_rename_confirm');
}

abstract final class AgentSettingsIds {
  static const agentKeyInput = 'agent-settings.agent-key-input';
  static const agentKeySave = 'agent-settings.agent-key-save';
  static const agentKeyMasked = 'agent-settings.agent-key-masked';
  static const agentKeyRemove = 'agent-settings.agent-key-remove';
  static const agentProviderRow = 'agent-settings.agent-provider-row';
  static const agentProviderActive = 'agent-settings.agent-provider-active';
  static const agentProviderSelect = 'agent-settings.agent-provider-select';
  static const agentCustomBase = 'agent-settings.agent-custom-base';
  static const agentModelField = 'agent-settings.agent-model-field';
  static const agentModelLoad = 'agent-settings.agent-model-load';
  static const agentEffortSelect = 'agent-settings.agent-effort-select';
  static const agentMaxTokensField = 'agent-settings.agent-max-tokens-field';
  static const agentAccessRoom = 'agent-settings.agent-access-room';
  static const agentAccessRevoke = 'agent-settings.agent-access-revoke';
  static const agentAccessEmpty = 'agent-settings.agent-access-empty';
}

abstract final class AgentSettingsKeys {
  static ValueKey<String> agentKeyInput(String providerId) =>
      ValueKey<String>('agent_key_input_$providerId');
  static ValueKey<String> agentKeySave(String providerId) =>
      ValueKey<String>('agent_key_save_$providerId');
  static ValueKey<String> agentKeyMasked(String providerId) =>
      ValueKey<String>('agent_key_masked_$providerId');
  static ValueKey<String> agentKeyRemove(String providerId) =>
      ValueKey<String>('agent_key_remove_$providerId');
  static ValueKey<String> agentProviderRow(String providerId) =>
      ValueKey<String>('agent_provider_row_$providerId');
  static ValueKey<String> agentProviderActive(String providerId) =>
      ValueKey<String>('agent_provider_active_$providerId');
  static const agentProviderSelect = ValueKey<String>('agent_provider_select');
  static const agentCustomBase = ValueKey<String>('agent_custom_base');
  static const agentModelField = ValueKey<String>('agent_model_field');
  static const agentModelLoad = ValueKey<String>('agent_model_load');
  static const agentEffortSelect = ValueKey<String>('agent_effort_select');
  static const agentMaxTokensField = ValueKey<String>('agent_max_tokens_field');
  static ValueKey<String> agentAccessRoom(String roomId) =>
      ValueKey<String>('agent_access_room_$roomId');
  static ValueKey<String> agentAccessRevoke(String roomId) =>
      ValueKey<String>('agent_access_revoke_$roomId');
  static const agentAccessEmpty = ValueKey<String>('agent_access_empty');
}

abstract final class StoryComposerIds {
  static const storyPickCamera = 'story-composer.story-pick-camera';
  static const storyPickPhoto = 'story-composer.story-pick-photo';
  static const storyPickVideo = 'story-composer.story-pick-video';
  static const storyPreviewGesture = 'story-composer.story-preview-gesture';
  static const storyCaptionField = 'story-composer.story-caption-field';
  static const storyPostButton = 'story-composer.story-post-button';
  static const storyChangeMedia = 'story-composer.story-change-media';
}

abstract final class StoryComposerKeys {
  static const storyPickCamera = ValueKey<String>('story_pick_camera');
  static const storyPickPhoto = ValueKey<String>('story_pick_photo');
  static const storyPickVideo = ValueKey<String>('story_pick_video');
  static const storyPreviewGesture = ValueKey<String>('story_preview_gesture');
  static const storyCaptionField = ValueKey<String>('story_caption_field');
  static const storyPostButton = ValueKey<String>('story_post_button');
  static const storyChangeMedia = ValueKey<String>('story_change_media');
}

abstract final class AdaptiveShellIds {
  static const sidebarResizeHandle = 'adaptive-shell.sidebar-resize-handle';
  static const sidebarCollapseButton = 'adaptive-shell.sidebar-collapse-button';
}

abstract final class AdaptiveShellKeys {
  static const sidebarResizeHandle = ValueKey<String>('sidebar-resize-handle');
  static const sidebarCollapseButton =
      ValueKey<String>('sidebar-collapse-button');
}

abstract final class HubOverviewIds {
  static const project = 'hub-overview.project';
  static const projectCurrent = 'hub-overview.project-current';
  static const projectFilter = 'hub-overview.project-filter';
  static const noProject = 'hub-overview.no-project';
  static const moreOpen = 'hub-overview.more-open';
  static const newTask = 'hub-overview.new-task';
  static const addTask = 'hub-overview.add-task';
  static const columnOpen = 'hub-overview.column-open';
  static const columnClosed = 'hub-overview.column-closed';
  static const columnWork = 'hub-overview.column-work';
  static const depGraph = 'hub-overview.dep-graph';
  static const progress = 'hub-overview.progress';
  static const columnReview = 'hub-overview.column-review';
  static const columnCi = 'hub-overview.column-ci';
  static const reviewMarks = 'hub-overview.review-marks';
  static const tempo = 'hub-overview.tempo';
  static const machines = 'hub-overview.machines';
  static const resources = 'hub-overview.resources';
  static const navLaws = 'hub-overview.nav-laws';
  static const navJournal = 'hub-overview.nav-journal';
  static const navResources = 'hub-overview.nav-resources';
  static const navLines = 'hub-overview.nav-lines';
  static const presenceMore = 'hub-overview.presence-more';
  static const presenceAll = 'hub-overview.presence-all';
  static const resourcesSearch = 'hub-overview.resources-search';
  static const resourcesKind = 'hub-overview.resources-kind';
  static const resourcesRow = 'hub-overview.resources-row';
  static const resourcesCount = 'hub-overview.resources-count';
  static const resourcesPrev = 'hub-overview.resources-prev';
  static const resourcesNext = 'hub-overview.resources-next';
  static const resourcesDepth = 'hub-overview.resources-depth';
  static const resourcesTree = 'hub-overview.resources-tree';
  static const resourcesPartial = 'hub-overview.resources-partial';
  static const resourcesEmpty = 'hub-overview.resources-empty';
  static const resource = 'hub-overview.resource';
  static const resourceCaption = 'hub-overview.resource-caption';
  static const morningReport = 'hub-overview.morning-report';
  static const whatsNew = 'hub-overview.whats-new';
  static const newTaskOpen = 'hub-overview.new-task-open';
  static const taskStatus = 'hub-overview.task-status';
  static const taskMeta = 'hub-overview.task-meta';
  static const taskText = 'hub-overview.task-text';
  static const taskTextPartial = 'hub-overview.task-text-partial';
  static const taskHistory = 'hub-overview.task-history';
  static const invite = 'hub-overview.invite';
  static const connect = 'hub-overview.connect';
  static const syncState = 'hub-overview.sync-state';
  static const keyUnavailable = 'hub-overview.key-unavailable';
  static const loadLine = 'hub-overview.load-line';
  static const loadRetry = 'hub-overview.load-retry';
  static const entry = 'hub-overview.entry';
  static const rowState = 'hub-overview.row-state';
  static const link = 'hub-overview.link';
  static const hintConnect = 'hub-overview.hint-connect';
  static const closedToggle = 'hub-overview.closed-toggle';
  static const errorLine = 'hub-overview.error-line';
  static const errorDetails = 'hub-overview.error-details';
  static const errorDetailsText = 'hub-overview.error-details-text';
  static const errorDetailsCopy = 'hub-overview.error-details-copy';
  static const errorDetailsClose = 'hub-overview.error-details-close';
  static const emptyHint = 'hub-overview.empty-hint';
  static const codeError = 'hub-overview.code-error';
  static const projectHead = 'hub-overview.project-head';
  static const metric = 'hub-overview.metric';
  static const cardStatus = 'hub-overview.card-status';
  static const cardMark = 'hub-overview.card-mark';
  static const cardPriority = 'hub-overview.card-priority';
  static const cardAssignee = 'hub-overview.card-assignee';
  static const cardUpdated = 'hub-overview.card-updated';
}

abstract final class HubOverviewKeys {
  static ValueKey<String> resourcesKind(String kind) =>
      ValueKey<String>('hub-resources-kind-$kind');
  static ValueKey<String> resourcesRow(String name) =>
      ValueKey<String>('hub-resources-row-$name');
  static ValueKey<String> resourcesDepth(String steps) =>
      ValueKey<String>('hub-resources-depth-$steps');
  static ValueKey<String> resource(String name) =>
      ValueKey<String>('hub-resource-$name');
  static ValueKey<String> cardStatus(String taskId) =>
      ValueKey<String>('hub-card-status-$taskId');
  static ValueKey<String> cardMark(String taskId) =>
      ValueKey<String>('hub-card-mark-$taskId');
  static ValueKey<String> cardPriority(String taskId) =>
      ValueKey<String>('hub-card-priority-$taskId');
  static ValueKey<String> cardAssignee(String taskId) =>
      ValueKey<String>('hub-card-assignee-$taskId');
  static ValueKey<String> cardUpdated(String taskId) =>
      ValueKey<String>('hub-card-updated-$taskId');
}

abstract final class FleetHubIds {
  static const space = 'fleet-hub.space';
  static const sync = 'fleet-hub.sync';
  static const projectRoom = 'fleet-hub.project-room';
  static const agentContact = 'fleet-hub.agent-contact';
  static const taskCard = 'fleet-hub.task-card';
  static const taskStatus = 'fleet-hub.task-status';
  static const taskThread = 'fleet-hub.task-thread';
  static const agentStep = 'fleet-hub.agent-step';
  static const hubBoard = 'fleet-hub.hub-board';
  static const hubTaskButton = 'fleet-hub.hub-task-button';
}

abstract final class FleetHubKeys {
  static const space = ValueKey<String>('fleet_hub_space');
  static const projectRoom = ValueKey<String>('fleet_hub_project_room');
  static const agentContact = ValueKey<String>('fleet_hub_agent_contact');
}

abstract final class AppShellIds {
  static const root = 'app-shell.root';
  static const rail = 'app-shell.rail';
  static const railNewChat = 'app-shell.rail-new-chat';
  static const railAvatar = 'app-shell.rail-avatar';
  static const railChats = 'app-shell.rail-chats';
  static const railHub = 'app-shell.rail-hub';
  static const railDirectory = 'app-shell.rail-directory';
  static const railSettings = 'app-shell.rail-settings';
  static const tabBar = 'app-shell.tab-bar';
  static const tabChats = 'app-shell.tab-chats';
  static const tabHub = 'app-shell.tab-hub';
  static const tabDirectory = 'app-shell.tab-directory';
  static const tabSettings = 'app-shell.tab-settings';
  static const chatPane = 'app-shell.chat-pane';
  static const chatPaneEmpty = 'app-shell.chat-pane-empty';
}

abstract final class AppShellKeys {
  static const root = ValueKey<String>('app_shell_root');
  static const rail = ValueKey<String>('app_shell_rail');
  static const railNewChat = ValueKey<String>('app_shell_rail_new_chat');
  static const railAvatar = ValueKey<String>('app_shell_rail_avatar');
  static const railChats = ValueKey<String>('app_shell_rail_chats');
  static const railHub = ValueKey<String>('app_shell_rail_hub');
  static const railDirectory = ValueKey<String>('app_shell_rail_directory');
  static const railSettings = ValueKey<String>('app_shell_rail_settings');
  static const tabBar = ValueKey<String>('app_shell_tab_bar');
  static const tabChats = ValueKey<String>('app_shell_tab_chats');
  static const tabHub = ValueKey<String>('app_shell_tab_hub');
  static const tabDirectory = ValueKey<String>('app_shell_tab_directory');
  static const tabSettings = ValueKey<String>('app_shell_tab_settings');
  static const chatPane = ValueKey<String>('app_shell_chat_pane');
  static const chatPaneEmpty = ValueKey<String>('app_shell_chat_pane_empty');
}
