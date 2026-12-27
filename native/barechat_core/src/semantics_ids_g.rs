// GENERATED - do not edit, run python3 scripts/gen_schema.py
//
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Semantics identifiers, one module per screen, as the schema declares them.

pub mod login {
    pub const HOMESERVER: &str = "login.homeserver";
    pub const USERNAME: &str = "login.username";
    pub const PASSWORD: &str = "login.password";
    pub const SIGN_IN: &str = "login.sign-in";
    pub const FORGOT_PASSWORD: &str = "login.forgot-password";
    pub const REGISTER: &str = "login.register";
    pub const ERROR: &str = "login.error";
    pub const LOGO: &str = "login.logo";
    pub const ADD_ACCOUNT_CLOSE: &str = "login.add-account-close";
    pub const CONTINUE_WITHOUT_ACCOUNT: &str = "login.continue-without-account";
    pub const ADD_ACCOUNT_NOTE: &str = "login.add-account-note";
    pub const SIGN_IN_FOCUS_RING: &str = "login.sign-in-focus-ring";
    pub const CONNECTION_NOTE: &str = "login.connection-note";
    pub const CONNECTION_WARNING: &str = "login.connection-warning";
    pub const WIDE_FORM: &str = "login.wide-form";
}

pub mod user_settings {
    pub const SWITCH_ACCOUNT: &str = "user-settings.switch-account";
    pub const LOADING_PROFILE: &str = "user-settings.loading-profile";
    pub const SERVER_UNAVAILABLE: &str = "user-settings.server-unavailable";
    pub const CUSTOM_FIELDS_TIMED_OUT: &str = "user-settings.custom-fields-timed-out";
    pub const DANGER_ZONE: &str = "user-settings.danger-zone";
    pub const APP_SETTINGS: &str = "user-settings.app-settings";
    pub const WHATS_NEW: &str = "user-settings.whats-new";
    pub const EXPORT_SESSION: &str = "user-settings.export-session";
    pub const EXPORT_EXPLANATION: &str = "user-settings.export-explanation";
    pub const EXPORT_ERROR: &str = "user-settings.export-error";
    pub const EXPORT_SUBMIT: &str = "user-settings.export-submit";
}

pub mod chatlist {
    pub const ROOM_TOOLTIP: &str = "chatlist.room-tooltip";
    pub const BC_CHAT_LIST_ITEM_HIGHLIGHT_CONTAINER: &str = "chatlist.bc-chat-list-item-highlight-container";
    pub const CHAT_LIST_ITEM_DISAMBIGUATOR: &str = "chatlist.chat-list-item-disambiguator";
    pub const MORE_FILTERS: &str = "chatlist.more-filters";
    pub const FAVOURITES_SECTION_HEADER: &str = "chatlist.favourites-section-header";
    pub const INACTIVE_SECTION_HEADER: &str = "chatlist.inactive-section-header";
    pub const POPUP_ROOM_OPTIONS: &str = "chatlist.popup-room-options";
    pub const MENU_JOIN_ROOM: &str = "chatlist.menu-join-room";
    pub const MENU_NEW_DM: &str = "chatlist.menu-new-dm";
    pub const MENU_NEW_GROUP: &str = "chatlist.menu-new-group";
    pub const MENU_NEW_SPACE: &str = "chatlist.menu-new-space";
    pub const MENU_HIDE_EMPTY: &str = "chatlist.menu-hide-empty";
    pub const MENU_MANUAL_ORDER: &str = "chatlist.menu-manual-order";
    pub const ROOM_PREVIEW: &str = "chatlist.room-preview";
    pub const ROOM_NAME: &str = "chatlist.room-name";
    pub const ROOM_ROW: &str = "chatlist.room-row";
    pub const MENU_LOGOUT: &str = "chatlist.menu-logout";
    pub const MENU_LOGOUT_DEVICES: &str = "chatlist.menu-logout-devices";
    pub const SYNC_STATUS: &str = "chatlist.sync-status";
    pub const SEARCH_FIELD: &str = "chatlist.search-field";
    pub const SEARCH_SUMMARY: &str = "chatlist.search-summary";
}

pub mod settings_nav {
    pub const SECTION: &str = "settings-nav.section";
}

pub mod app_settings {
    pub const AGENT_SETTINGS_TILE: &str = "app-settings.agent-settings-tile";
    pub const AGENT_MCP_TILE: &str = "app-settings.agent-mcp-tile";
    pub const BACK: &str = "app-settings.back";
    pub const CLEAR_RECENT_EMOJI: &str = "app-settings.clear-recent-emoji";
    pub const CLEAR_RECENT_STICKERS: &str = "app-settings.clear-recent-stickers";
    pub const ABOUT: &str = "app-settings.about";
    pub const SOURCE_CODE: &str = "app-settings.source-code";
    pub const BUG_REPORT: &str = "app-settings.bug-report";
    pub const WEBSITE: &str = "app-settings.website";
    pub const STRING_ROW: &str = "app-settings.string-row";
    pub const EDIT_STRING_FIELD: &str = "app-settings.edit-string-field";
    pub const EDIT_CANCEL: &str = "app-settings.edit-cancel";
    pub const EDIT_SAVE: &str = "app-settings.edit-save";
}

pub mod media_settings {
    pub const MEDIA_ARCHIVE_TILE: &str = "media-settings.media-archive-tile";
    pub const MEDIA_ARCHIVE_DELETE: &str = "media-settings.media-archive-delete";
    pub const AUTO_LOAD_IMAGES: &str = "media-settings.auto-load-images";
    pub const LINK_PREVIEWS: &str = "media-settings.link-previews";
    pub const SHOW_CAPTIONS: &str = "media-settings.show-captions";
    pub const CLEAR_MEDIA_CACHE: &str = "media-settings.clear-media-cache";
    pub const DELETE_DIALOG_CANCEL: &str = "media-settings.delete-dialog-cancel";
    pub const DELETE_DIALOG_CONFIRM: &str = "media-settings.delete-dialog-confirm";
    pub const FONT_SIZE_SLIDER: &str = "media-settings.font-size-slider";
    pub const STICKER_SIZE_SLIDER: &str = "media-settings.sticker-size-slider";
    pub const PREVIEW_LINES_SLIDER: &str = "media-settings.preview-lines-slider";
    pub const BUBBLE_RADIUS_SLIDER: &str = "media-settings.bubble-radius-slider";
}

pub mod room_settings {
    pub const AUTO_SAVE_MEDIA: &str = "room-settings.auto-save-media";
    pub const BACK: &str = "room-settings.back";
    pub const CHANGE_AVATAR: &str = "room-settings.change-avatar";
    pub const MEMBER_SEARCH: &str = "room-settings.member-search";
    pub const INVITE_MEMBER: &str = "room-settings.invite-member";
    pub const IS_DIRECT: &str = "room-settings.is-direct";
    pub const MENTIONS_ONLY: &str = "room-settings.mentions-only";
    pub const MUTED: &str = "room-settings.muted";
    pub const ENABLE_ENCRYPTION: &str = "room-settings.enable-encryption";
    pub const RESET_ENCRYPTION_KEYS: &str = "room-settings.reset-encryption-keys";
    pub const CLEAR_LOCAL_CACHE: &str = "room-settings.clear-local-cache";
    pub const CLEAR_ALL_MESSAGES: &str = "room-settings.clear-all-messages";
    pub const LEAVE_ROOM: &str = "room-settings.leave-room";
    pub const FORGET_ROOM: &str = "room-settings.forget-room";
    pub const CONFIRM_FIELD: &str = "room-settings.confirm-field";
    pub const CONFIRM_CANCEL: &str = "room-settings.confirm-cancel";
    pub const CONFIRM_CLEAR: &str = "room-settings.confirm-clear";
    pub const NAME_FIELD: &str = "room-settings.name-field";
    pub const TOPIC_FIELD: &str = "room-settings.topic-field";
    pub const COPY_ROOM_NAME: &str = "room-settings.copy-room-name";
    pub const COPY_ROOM_ID: &str = "room-settings.copy-room-id";
    pub const COPY_TOPIC: &str = "room-settings.copy-topic";
    pub const SAVE_NAME_TOPIC: &str = "room-settings.save-name-topic";
    pub const ACL_ADD: &str = "room-settings.acl-add";
}

pub mod chat {
    pub const ROOM_UNAVAILABLE: &str = "chat.room-unavailable";
    pub const CHAT_BACK: &str = "chat.chat-back";
    pub const ENCRYPTION_STRIP: &str = "chat.encryption-strip";
    pub const CHECK_KEYS: &str = "chat.check-keys";
    pub const MESSAGE_LIST: &str = "chat.message-list";
    pub const STICKY_DAY: &str = "chat.sticky-day";
    pub const MESSAGE_BUBBLE: &str = "chat.message-bubble";
    pub const SERVICE_LINE: &str = "chat.service-line";
    pub const ENCRYPTION_DIVIDER: &str = "chat.encryption-divider";
    pub const UNENCRYPTED_MARK: &str = "chat.unencrypted-mark";
    pub const QUICK_REACTION: &str = "chat.quick-reaction";
    pub const HOVER_REPLY: &str = "chat.hover-reply";
    pub const HOVER_SELECT: &str = "chat.hover-select";
    pub const REACTION_CHIP: &str = "chat.reaction-chip";
    pub const MESSAGE_RETRY: &str = "chat.message-retry";
    pub const MESSAGE_RETRY_WORDS: &str = "chat.message-retry-words";
    pub const URL_PREVIEW_STACK: &str = "chat.url-preview-stack";
    pub const X_EDIT_VERSION: &str = "chat.x-edit-version";
    pub const BC_TIMESTAMP_TEXT: &str = "chat.bc-timestamp-text";
    pub const CHAT_HEADER_ROOM_NAME: &str = "chat.chat-header-room-name";
    pub const CHAT_HEADER_SUBTITLE: &str = "chat.chat-header-subtitle";
    pub const CHAT_COMPOSER_ATTACH_FILE: &str = "chat.chat-composer-attach-file";
    pub const ATTACH_SHEET_CAMERA: &str = "chat.attach-sheet-camera";
    pub const ATTACH_SHEET_PHOTOS: &str = "chat.attach-sheet-photos";
    pub const ATTACH_SHEET_FILES: &str = "chat.attach-sheet-files";
    pub const ATTACH_SHEET_LOCATION: &str = "chat.attach-sheet-location";
    pub const ATTACH_SHEET_LIVE_LOCATION: &str = "chat.attach-sheet-live-location";
    pub const ATTACH_SHEET_GIF: &str = "chat.attach-sheet-gif";
    pub const ATTACH_SHEET_SCHEDULE_SEND: &str = "chat.attach-sheet-schedule-send";
    pub const RECENT_FILES_BROWSE: &str = "chat.recent-files-browse";
    pub const RECENT_FILES_ITEM: &str = "chat.recent-files-item";
    pub const CHAT_COMPOSER_EMOJI_ENTRY: &str = "chat.chat-composer-emoji-entry";
    pub const CHAT_COMPOSER_FORMATTING: &str = "chat.chat-composer-formatting";
    pub const COMPOSER_SELF_DESTRUCT: &str = "chat.composer-self-destruct";
    pub const SELF_DESTRUCT_OFF: &str = "chat.self-destruct-off";
    pub const ATTACHMENT_EDIT: &str = "chat.attachment-edit";
    pub const ATTACHMENT_REMOVE: &str = "chat.attachment-remove";
    pub const REPLY_CANCEL: &str = "chat.reply-cancel";
    pub const CHAT_COMPOSER_FIELD: &str = "chat.chat-composer-field";
    pub const CHAT_COMPOSER_EMOJI_STICKERS: &str = "chat.chat-composer-emoji-stickers";
    pub const CHAT_COMPOSER_STICKER_ENTRY: &str = "chat.chat-composer-sticker-entry";
    pub const CHAT_SEND_BUTTON: &str = "chat.chat-send-button";
    pub const REMOVE_METADATA_TOGGLE: &str = "chat.remove-metadata-toggle";
    pub const TIMELINE_BOX: &str = "chat.timeline-box";
    pub const X_EDIT_HISTORY_DIALOG: &str = "chat.x-edit-history-dialog";
    pub const X_EDIT_HISTORY_OPEN: &str = "chat.x-edit-history-open";
    pub const CHAT_MENU_EDIT: &str = "chat.chat-menu-edit";
    pub const CHAT_MENU_DELETE: &str = "chat.chat-menu-delete";
    pub const CHAT_MENU_REPORT: &str = "chat.chat-menu-report";
    pub const CHAT_DELETE_CONFIRM: &str = "chat.chat-delete-confirm";
    pub const X_TICK_DELETED: &str = "chat.x-tick-deleted";
    pub const X_TICK_DELIVERED: &str = "chat.x-tick-delivered";
    pub const X_TICK_READ: &str = "chat.x-tick-read";
    pub const X_TICK_SENT: &str = "chat.x-tick-sent";
    pub const CANCEL_UPLOAD: &str = "chat.cancel-upload";
    pub const UPLOADING_INDICATOR: &str = "chat.uploading-indicator";
    pub const PREPARING_FILES: &str = "chat.preparing-files";
    pub const CANCEL_PREPARING_FILES: &str = "chat.cancel-preparing-files";
    pub const VIDEO_NOTE_BUBBLE: &str = "chat.video-note-bubble";
    pub const ATTACH_VIDEO_NOTE: &str = "chat.attach-video-note";
    pub const SCHEDULED_BANNER: &str = "chat.scheduled-banner";
    pub const SCHEDULED_MANAGE: &str = "chat.scheduled-manage";
    pub const SCHEDULED_LIST: &str = "chat.scheduled-list";
    pub const SCHEDULED_ROW: &str = "chat.scheduled-row";
    pub const SCHEDULED_CANCEL: &str = "chat.scheduled-cancel";
    pub const SCHEDULED_UNAVAILABLE: &str = "chat.scheduled-unavailable";
    pub const SCHEDULED_EMPTY: &str = "chat.scheduled-empty";
    pub const ROOM_OPTIONS: &str = "chat.room-options";
    pub const MENU_ROOM_SETTINGS: &str = "chat.menu-room-settings";
}

pub mod sticker_manager {
    pub const IMPORT_PACK: &str = "sticker-manager.import-pack";
    pub const IMPORT_PHOTOS: &str = "sticker-manager.import-photos";
    pub const STICKER_TILE: &str = "sticker-manager.sticker-tile";
}

pub mod startup_error {
    pub const TITLE: &str = "startup-error.title";
    pub const DETAILS: &str = "startup-error.details";
    pub const RETRY: &str = "startup-error.retry";
    pub const RESET: &str = "startup-error.reset";
    pub const RESET_UNSENT: &str = "startup-error.reset-unsent";
}

pub mod dialog {
    pub const CONFIRM: &str = "dialog.confirm";
    pub const LINK_ANSWER: &str = "dialog.link-answer";
    pub const LINK_USER_MESSAGE: &str = "dialog.link-user-message";
    pub const SIGNING_OUT: &str = "dialog.signing-out";
    pub const CANCEL: &str = "dialog.cancel";
    pub const CLOSE: &str = "dialog.close";
    pub const RECOVERY_CLOSE: &str = "dialog.recovery-close";
    pub const SECRET_COPY: &str = "dialog.secret-copy";
    pub const NEW_GROUP_ENCRYPT_SWITCH: &str = "dialog.new-group-encrypt-switch";
    pub const REPORT_REASON_FIELD: &str = "dialog.report-reason-field";
    pub const REPORT_CONFIRM: &str = "dialog.report-confirm";
}

pub mod member_list {
    pub const MEMBER_ROW: &str = "member-list.member-row";
    pub const IGNORE_USER: &str = "member-list.ignore-user";
    pub const UNIGNORE_USER: &str = "member-list.unignore-user";
    pub const SET_NICKNAME: &str = "member-list.set-nickname";
    pub const REMOVE_MEMBER: &str = "member-list.remove-member";
    pub const UNBAN_MEMBER: &str = "member-list.unban-member";
}

pub mod whats_new {
    pub const NOTES: &str = "whats-new.notes";
    pub const NOTE: &str = "whats-new.note";
    pub const CLOSE: &str = "whats-new.close";
}

pub mod story_viewer {
    pub const STORY_MEDIA: &str = "story-viewer.story-media";
    pub const STORY_HEADER: &str = "story-viewer.story-header";
    pub const STORY_PROGRESS_BAR: &str = "story-viewer.story-progress-bar";
    pub const STORY_DELETE_BUTTON: &str = "story-viewer.story-delete-button";
    pub const STORY_OVERLAY_TEXT: &str = "story-viewer.story-overlay-text";
}

pub mod stories_bar {
    pub const STORY_AVATAR: &str = "stories-bar.story-avatar";
    pub const STORY_RING: &str = "stories-bar.story-ring";
    pub const ADD_STORY_SLOT: &str = "stories-bar.add-story-slot";
}

pub mod url_preview {
    pub const PREVIEW: &str = "url-preview.preview";
}

pub mod spaces_sidebar {
    pub const ROW: &str = "spaces-sidebar.row";
    pub const TOGGLE: &str = "spaces-sidebar.toggle";
    pub const RAIL_RESIZE_HANDLE: &str = "spaces-sidebar.rail-resize-handle";
    pub const RAIL_COLLAPSE_BUTTON: &str = "spaces-sidebar.rail-collapse-button";
}

pub mod app_lock {
    pub const RETRY_WAIT: &str = "app-lock.retry-wait";
    pub const DEVICE_CONFIRM: &str = "app-lock.device-confirm";
}

pub mod agent_chat {
    pub const AGENT_TOOL_ROW: &str = "agent-chat.agent-tool-row";
    pub const AGENT_TOOL_NAME: &str = "agent-chat.agent-tool-name";
    pub const AGENT_TOOL_OBJECT: &str = "agent-chat.agent-tool-object";
    pub const AGENT_TOOL_OUTCOME: &str = "agent-chat.agent-tool-outcome";
    pub const AGENT_CONFIRM_CARD: &str = "agent-chat.agent-confirm-card";
    pub const AGENT_CONFIRM_ADDRESS: &str = "agent-chat.agent-confirm-address";
    pub const AGENT_CONFIRM_SAME_NAME: &str = "agent-chat.agent-confirm-same-name";
    pub const AGENT_CONFIRM_DECLINE: &str = "agent-chat.agent-confirm-decline";
    pub const AGENT_CONFIRM_SEND: &str = "agent-chat.agent-confirm-send";
    pub const AGENT_INPUT: &str = "agent-chat.agent-input";
    pub const AGENT_SEND: &str = "agent-chat.agent-send";
    pub const AGENT_CLEAR: &str = "agent-chat.agent-clear";
    pub const AGENT_NEW_CHAT: &str = "agent-chat.agent-new-chat";
    pub const AGENT_MCP: &str = "agent-chat.agent-mcp";
    pub const AGENT_CONFIRM_TEXT: &str = "agent-chat.agent-confirm-text";
    pub const AGENT_NO_MODEL: &str = "agent-chat.agent-no-model";
    pub const AGENT_CHOOSE_MODEL: &str = "agent-chat.agent-choose-model";
    pub const AGENT_MODEL_FAILED: &str = "agent-chat.agent-model-failed";
    pub const AGENT_MODEL_FAILED_WHY: &str = "agent-chat.agent-model-failed-why";
    pub const AGENT_MODEL_RETRY: &str = "agent-chat.agent-model-retry";
    pub const AGENT_MODEL_CHIP: &str = "agent-chat.agent-model-chip";
    pub const AGENT_PROVIDER_SELECT: &str = "agent-chat.agent-provider-select";
    pub const AGENT_MODEL_OPTION: &str = "agent-chat.agent-model-option";
    pub const AGENT_MODEL_MANUAL: &str = "agent-chat.agent-model-manual";
    pub const AGENT_MODEL_USE: &str = "agent-chat.agent-model-use";
    pub const AGENT_EFFORT_SELECT: &str = "agent-chat.agent-effort-select";
    pub const AGENT_HUB_TASK: &str = "agent-chat.agent-hub-task";
    pub const AGENT_HUB_TASK_ERROR: &str = "agent-chat.agent-hub-task-error";
    pub const AGENT_HUB_TASK_DETAILS: &str = "agent-chat.agent-hub-task-details";
    pub const AGENT_HUB_OVERVIEW: &str = "agent-chat.agent-hub-overview";
    pub const AGENT_TYPING: &str = "agent-chat.agent-typing";
    pub const AGENT_MODEL_PICKER: &str = "agent-chat.agent-model-picker";
    pub const AGENT_EFFORT_OPTION_AUTO: &str = "agent-chat.agent-effort-option-auto";
    pub const AGENT_EFFORT_OPTION_LOW: &str = "agent-chat.agent-effort-option-low";
    pub const AGENT_EFFORT_OPTION_MEDIUM: &str = "agent-chat.agent-effort-option-medium";
    pub const AGENT_EFFORT_OPTION_HIGH: &str = "agent-chat.agent-effort-option-high";
    pub const AGENT_EFFORT_OPTION_XHIGH: &str = "agent-chat.agent-effort-option-xhigh";
    pub const AGENT_EFFORT_OPTION_MAX: &str = "agent-chat.agent-effort-option-max";
    pub const AGENT_EMPTY_CHAT: &str = "agent-chat.agent-empty-chat";
    pub const AGENT_BACK: &str = "agent-chat.agent-back";
    pub const AGENT_SIGNED_OUT_NOTE: &str = "agent-chat.agent-signed-out-note";
    pub const AGENT_STORE_UNAVAILABLE: &str = "agent-chat.agent-store-unavailable";
    pub const AGENT_START_OVER: &str = "agent-chat.agent-start-over";
    pub const AGENT_START_OVER_CONFIRM: &str = "agent-chat.agent-start-over-confirm";
    pub const AGENT_USER_MESSAGE: &str = "agent-chat.agent-user-message";
    pub const AGENT_REPLY: &str = "agent-chat.agent-reply";
    pub const AGENT_ERROR: &str = "agent-chat.agent-error";
}

pub mod agent_mcp {
    pub const MCP_COMMAND: &str = "agent-mcp.mcp-command";
    pub const MCP_ARGS: &str = "agent-mcp.mcp-args";
    pub const MCP_CONNECT: &str = "agent-mcp.mcp-connect";
    pub const MCP_ERROR: &str = "agent-mcp.mcp-error";
    pub const MCP_RESULT: &str = "agent-mcp.mcp-result";
    pub const MCP_CONFIRM_DIALOG: &str = "agent-mcp.mcp-confirm-dialog";
    pub const MCP_CONFIRM_YES: &str = "agent-mcp.mcp-confirm-yes";
    pub const MCP_CONFIRM_NO: &str = "agent-mcp.mcp-confirm-no";
    pub const MCP_ARGS_INPUT: &str = "agent-mcp.mcp-args-input";
    pub const MCP_ARGS_OK: &str = "agent-mcp.mcp-args-ok";
    pub const MCP_TOOL: &str = "agent-mcp.mcp-tool";
}

pub mod local_home {
    pub const LOCAL_SEARCH: &str = "local-home.local-search";
    pub const LOCAL_ADD_ACCOUNT: &str = "local-home.local-add-account";
    pub const LOCAL_ADD_ACCOUNT_ACTION: &str = "local-home.local-add-account-action";
    pub const LOCAL_DIRECTORY_NOTE: &str = "local-home.local-directory-note";
    pub const LOCAL_DIRECTORY_ADD_ACCOUNT: &str = "local-home.local-directory-add-account";
    pub const LOCAL_SETTINGS_ADD_ACCOUNT: &str = "local-home.local-settings-add-account";
    pub const LOCAL_SETTINGS_AGENT: &str = "local-home.local-settings-agent";
    pub const LOCAL_SETTINGS_APP: &str = "local-home.local-settings-app";
    pub const LOCAL_SETTINGS_ABOUT: &str = "local-home.local-settings-about";
}

pub mod account_switch {
    pub const ACCOUNT_SWITCH_OPEN: &str = "account-switch.account-switch-open";
    pub const ACCOUNT_SWITCH_ROWS: &str = "account-switch.account-switch-rows";
    pub const ACCOUNT_SWITCH_ADD_ACCOUNT: &str = "account-switch.account-switch-add-account";
    pub const ACCOUNT_SWITCH_LOGOUT: &str = "account-switch.account-switch-logout";
}

pub mod backup {
    pub const BACKUP_ENABLE: &str = "backup.backup-enable";
    pub const BACKUP_KEY_NOTE: &str = "backup.backup-key-note";
    pub const BACKUP_KEY_UNSAVED_NOTE: &str = "backup.backup-key-unsaved-note";
    pub const BACKUP_SHOW_KEY: &str = "backup.backup-show-key";
    pub const BACKUP_COPY_KEY: &str = "backup.backup-copy-key";
    pub const BACKUP_KEY_SAVED: &str = "backup.backup-key-saved";
    pub const BACKUP_CHECK_KEY: &str = "backup.backup-check-key";
    pub const BACKUP_CHECK_INPUT: &str = "backup.backup-check-input";
    pub const BACKUP_CHECK_CONFIRM: &str = "backup.backup-check-confirm";
    pub const BACKUP_CHECK_RESULT: &str = "backup.backup-check-result";
    pub const BACKUP_NEW_KEY: &str = "backup.backup-new-key";
    pub const STATE_TITLE: &str = "backup.state-title";
}

pub mod agent_list_entry {
    pub const AGENT_LIST_ENTRY: &str = "agent-list-entry.agent-list-entry";
    pub const AGENT_LIST_ENTRY_SETUP: &str = "agent-list-entry.agent-list-entry-setup";
    pub const AGENT_LIST_UNAVAILABLE: &str = "agent-list-entry.agent-list-unavailable";
    pub const AGENT_LIST_CHAT: &str = "agent-list-entry.agent-list-chat";
    pub const AGENT_LIST_NEW_CHAT: &str = "agent-list-entry.agent-list-new-chat";
    pub const AGENT_LIST_DELETE_CONFIRM: &str = "agent-list-entry.agent-list-delete-confirm";
    pub const AGENT_LIST_RENAME: &str = "agent-list-entry.agent-list-rename";
    pub const AGENT_LIST_DELETE: &str = "agent-list-entry.agent-list-delete";
    pub const AGENT_LIST_RENAME_FIELD: &str = "agent-list-entry.agent-list-rename-field";
    pub const AGENT_LIST_RENAME_CONFIRM: &str = "agent-list-entry.agent-list-rename-confirm";
}

pub mod agent_settings {
    pub const AGENT_KEY_INPUT: &str = "agent-settings.agent-key-input";
    pub const AGENT_KEY_SAVE: &str = "agent-settings.agent-key-save";
    pub const AGENT_KEY_MASKED: &str = "agent-settings.agent-key-masked";
    pub const AGENT_KEY_REMOVE: &str = "agent-settings.agent-key-remove";
    pub const AGENT_PROVIDER_ROW: &str = "agent-settings.agent-provider-row";
    pub const AGENT_PROVIDER_ACTIVE: &str = "agent-settings.agent-provider-active";
    pub const AGENT_PROVIDER_SELECT: &str = "agent-settings.agent-provider-select";
    pub const AGENT_CUSTOM_BASE: &str = "agent-settings.agent-custom-base";
    pub const AGENT_MODEL_FIELD: &str = "agent-settings.agent-model-field";
    pub const AGENT_MODEL_LOAD: &str = "agent-settings.agent-model-load";
    pub const AGENT_EFFORT_SELECT: &str = "agent-settings.agent-effort-select";
    pub const AGENT_MAX_TOKENS_FIELD: &str = "agent-settings.agent-max-tokens-field";
    pub const AGENT_ACCESS_ROOM: &str = "agent-settings.agent-access-room";
    pub const AGENT_ACCESS_REVOKE: &str = "agent-settings.agent-access-revoke";
    pub const AGENT_ACCESS_EMPTY: &str = "agent-settings.agent-access-empty";
}

pub mod story_composer {
    pub const STORY_PICK_CAMERA: &str = "story-composer.story-pick-camera";
    pub const STORY_PICK_PHOTO: &str = "story-composer.story-pick-photo";
    pub const STORY_PICK_VIDEO: &str = "story-composer.story-pick-video";
    pub const STORY_PREVIEW_GESTURE: &str = "story-composer.story-preview-gesture";
    pub const STORY_CAPTION_FIELD: &str = "story-composer.story-caption-field";
    pub const STORY_POST_BUTTON: &str = "story-composer.story-post-button";
    pub const STORY_CHANGE_MEDIA: &str = "story-composer.story-change-media";
}

pub mod adaptive_shell {
    pub const SIDEBAR_RESIZE_HANDLE: &str = "adaptive-shell.sidebar-resize-handle";
    pub const SIDEBAR_COLLAPSE_BUTTON: &str = "adaptive-shell.sidebar-collapse-button";
}

pub mod hub_overview {
    pub const PROJECT: &str = "hub-overview.project";
    pub const PROJECT_CURRENT: &str = "hub-overview.project-current";
    pub const PROJECT_FILTER: &str = "hub-overview.project-filter";
    pub const NO_PROJECT: &str = "hub-overview.no-project";
    pub const MORE_OPEN: &str = "hub-overview.more-open";
    pub const NEW_TASK: &str = "hub-overview.new-task";
    pub const ADD_TASK: &str = "hub-overview.add-task";
    pub const COLUMN_OPEN: &str = "hub-overview.column-open";
    pub const COLUMN_CLOSED: &str = "hub-overview.column-closed";
    pub const COLUMN_WORK: &str = "hub-overview.column-work";
    pub const DEP_GRAPH: &str = "hub-overview.dep-graph";
    pub const PROGRESS: &str = "hub-overview.progress";
    pub const COLUMN_REVIEW: &str = "hub-overview.column-review";
    pub const COLUMN_CI: &str = "hub-overview.column-ci";
    pub const REVIEW_MARKS: &str = "hub-overview.review-marks";
    pub const TEMPO: &str = "hub-overview.tempo";
    pub const MACHINES: &str = "hub-overview.machines";
    pub const RESOURCES: &str = "hub-overview.resources";
    pub const NAV_LAWS: &str = "hub-overview.nav-laws";
    pub const NAV_JOURNAL: &str = "hub-overview.nav-journal";
    pub const NAV_RESOURCES: &str = "hub-overview.nav-resources";
    pub const NAV_LINES: &str = "hub-overview.nav-lines";
    pub const PRESENCE_MORE: &str = "hub-overview.presence-more";
    pub const PRESENCE_ALL: &str = "hub-overview.presence-all";
    pub const RESOURCES_SEARCH: &str = "hub-overview.resources-search";
    pub const RESOURCES_KIND: &str = "hub-overview.resources-kind";
    pub const RESOURCES_ROW: &str = "hub-overview.resources-row";
    pub const RESOURCES_COUNT: &str = "hub-overview.resources-count";
    pub const RESOURCES_PREV: &str = "hub-overview.resources-prev";
    pub const RESOURCES_NEXT: &str = "hub-overview.resources-next";
    pub const RESOURCES_DEPTH: &str = "hub-overview.resources-depth";
    pub const RESOURCES_TREE: &str = "hub-overview.resources-tree";
    pub const RESOURCES_PARTIAL: &str = "hub-overview.resources-partial";
    pub const RESOURCES_EMPTY: &str = "hub-overview.resources-empty";
    pub const RESOURCE: &str = "hub-overview.resource";
    pub const RESOURCE_CAPTION: &str = "hub-overview.resource-caption";
    pub const MORNING_REPORT: &str = "hub-overview.morning-report";
    pub const WHATS_NEW: &str = "hub-overview.whats-new";
    pub const NEW_TASK_OPEN: &str = "hub-overview.new-task-open";
    pub const TASK_STATUS: &str = "hub-overview.task-status";
    pub const TASK_META: &str = "hub-overview.task-meta";
    pub const TASK_TEXT: &str = "hub-overview.task-text";
    pub const TASK_TEXT_PARTIAL: &str = "hub-overview.task-text-partial";
    pub const TASK_HISTORY: &str = "hub-overview.task-history";
    pub const INVITE: &str = "hub-overview.invite";
    pub const CONNECT: &str = "hub-overview.connect";
    pub const SYNC_STATE: &str = "hub-overview.sync-state";
    pub const KEY_UNAVAILABLE: &str = "hub-overview.key-unavailable";
    pub const LOAD_LINE: &str = "hub-overview.load-line";
    pub const LOAD_RETRY: &str = "hub-overview.load-retry";
    pub const ENTRY: &str = "hub-overview.entry";
    pub const ROW_STATE: &str = "hub-overview.row-state";
    pub const LINK: &str = "hub-overview.link";
    pub const HINT_CONNECT: &str = "hub-overview.hint-connect";
    pub const CLOSED_TOGGLE: &str = "hub-overview.closed-toggle";
    pub const ERROR_LINE: &str = "hub-overview.error-line";
    pub const ERROR_DETAILS: &str = "hub-overview.error-details";
    pub const ERROR_DETAILS_TEXT: &str = "hub-overview.error-details-text";
    pub const ERROR_DETAILS_COPY: &str = "hub-overview.error-details-copy";
    pub const ERROR_DETAILS_CLOSE: &str = "hub-overview.error-details-close";
    pub const EMPTY_HINT: &str = "hub-overview.empty-hint";
    pub const CODE_ERROR: &str = "hub-overview.code-error";
    pub const PROJECT_HEAD: &str = "hub-overview.project-head";
    pub const METRIC: &str = "hub-overview.metric";
    pub const CARD_STATUS: &str = "hub-overview.card-status";
    pub const CARD_MARK: &str = "hub-overview.card-mark";
    pub const CARD_PRIORITY: &str = "hub-overview.card-priority";
    pub const CARD_ASSIGNEE: &str = "hub-overview.card-assignee";
    pub const CARD_UPDATED: &str = "hub-overview.card-updated";
}

pub mod fleet_hub {
    pub const SPACE: &str = "fleet-hub.space";
    pub const SYNC: &str = "fleet-hub.sync";
    pub const PROJECT_ROOM: &str = "fleet-hub.project-room";
    pub const AGENT_CONTACT: &str = "fleet-hub.agent-contact";
    pub const TASK_CARD: &str = "fleet-hub.task-card";
    pub const TASK_STATUS: &str = "fleet-hub.task-status";
    pub const TASK_THREAD: &str = "fleet-hub.task-thread";
    pub const AGENT_STEP: &str = "fleet-hub.agent-step";
    pub const HUB_BOARD: &str = "fleet-hub.hub-board";
    pub const HUB_TASK_BUTTON: &str = "fleet-hub.hub-task-button";
}

pub mod app_shell {
    pub const ROOT: &str = "app-shell.root";
    pub const RAIL: &str = "app-shell.rail";
    pub const RAIL_NEW_CHAT: &str = "app-shell.rail-new-chat";
    pub const RAIL_AVATAR: &str = "app-shell.rail-avatar";
    pub const RAIL_CHATS: &str = "app-shell.rail-chats";
    pub const RAIL_HUB: &str = "app-shell.rail-hub";
    pub const RAIL_DIRECTORY: &str = "app-shell.rail-directory";
    pub const RAIL_SETTINGS: &str = "app-shell.rail-settings";
    pub const TAB_BAR: &str = "app-shell.tab-bar";
    pub const TAB_CHATS: &str = "app-shell.tab-chats";
    pub const TAB_HUB: &str = "app-shell.tab-hub";
    pub const TAB_DIRECTORY: &str = "app-shell.tab-directory";
    pub const TAB_SETTINGS: &str = "app-shell.tab-settings";
    pub const CHAT_PANE: &str = "app-shell.chat-pane";
    pub const CHAT_PANE_EMPTY: &str = "app-shell.chat-pane-empty";
}
