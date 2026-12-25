#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""START_MODULE_CHECK_PREFS_WRITES
purpose: preferences hold settings only. Every write of one in lib/ is a line of
  ALLOWED (file and the key expression as written); a new write without a line
  is red. What the user wrote or did goes to the device records
  (lib/barechat/app/device_records.dart), which are encrypted and on disk when
  the write is answered; preferences are plain text written some time later.
usage: check_prefs_writes.py [--root DIR] [--list]   Exit 0 clean, 1 otherwise.
END_MODULE_CHECK_PREFS_WRITES"""
import pathlib
import re
import sys

WRITE = re.compile(r'\.\s*set(?:String|StringList|Int|Bool|Double)\s*\(\s*([^,]+?)\s*,', re.S)

ALLOWED = {
    'lib/barechat/agent/domain/agent_store.dart': [
        'customBasePref',
        'effortPref',
        'maxTokensPref',
        'modelPref',
        'providerPref',
    ],
    'lib/barechat/agent/domain/room_access.dart': [
        '_name',
        'unreadableName',
    ],
    'lib/barechat/app/account_manager.dart': [
        '_keyAccounts',
        '_keyActive',
    ],
    'lib/barechat/app/app_state.dart': [
        "'app_lock_biometric_enabled'",
        "'app_lock_enabled'",
        "'custom_room_order'",
        "'favourites_section_collapsed'",
        "'imported_sticker_packs'",
        "'notification_sound'",
        "'push_unavailable_dialog_dismissed'",
        "'reaction_frequency'",
        "'recent_emoji'",
        "'recent_stickers'",
        "'room_folders'",
        "'saved_stickers'",
        "'slash_aliases'",
        "'sound_$roomId'",
        "'spaces_section_collapsed'",
        'PrefKeys.appLocale',
        'PrefKeys.localMode',
        'PrefKeys.manualOrder',
        'PrefKeys.roomListFilter',
        'PrefKeys.unreadRooms',
        'PrefKeys.wallpaperPath',
        'key',
    ],
    'lib/barechat/app/push_usecase.dart': [
        'kPushPermissionAskedKey',
    ],
    'lib/barechat/app/shown_notifications.dart': [
        'shownNotificationsKey',
    ],
    'lib/barechat/domain/hidden_messages.dart': [
        'keyFor(roomId)',
    ],
    # Holds message texts: moves to the records of its account next, and
    # this line goes with it.
    'lib/barechat/domain/scheduled_send_usecase.dart': [
        '_prefsKey',
    ],
    'lib/barechat/domain/sync_usecase.dart': [
        '_kKnownLatestEventsPrefsKey',
    ],
    'lib/barechat/domain/thread_unread.dart': [
        '_prefsKey',
    ],
    'lib/barechat/features/media_autosave.dart': [
        'doneKey(roomId)',
        'enabledKey(roomId)',
    ],
    'lib/barechat/ui/chat_controller.dart': [
        '_reactionIdsKey',
    ],
    'lib/barechat/ui/chat_list.dart': [
        "'whats_new_seen_version'",
        '_inactiveExpandedPref',
    ],
    'lib/barechat/ui/devices_page.dart': [
        "'cross_signing_set_up_$uid'",
        "'device_name_${device.deviceId}'",
    ],
    'lib/barechat/ui/login.dart': [
        '_lastHsKey',
    ],
    'lib/barechat/ui/thread_view.dart': [
        '_persistedOffsetKey(widget.rootEvent.id)',
    ],
    'lib/barechat/ui/widgets/adaptive_chat_shell.dart': [
        'SettingKeys.roomListSidebar',
        'SettingKeys.sidebarWidth',
    ],
    'lib/barechat/ui/widgets/spaces_sidebar.dart': [
        'SettingKeys.spacesSidebar',
        'SettingKeys.spacesSidebarWidth',
    ],
    'lib/config/setting_keys.dart': [
        'key',
        'setting.key',
    ],
    'lib/widgets/theme_builder.dart': [
        'widget.primaryColorSettingsKey',
        'widget.themeModeSettingsKey',
    ],
}


def writes(root):
    out = set()
    for path in sorted((root / 'lib').rglob('*.dart')):
        text = path.read_text(encoding='utf-8')
        if 'SharedPreferences' not in text:
            continue
        rel = path.relative_to(root).as_posix()
        for m in WRITE.finditer(text):
            out.add((rel, ' '.join(m.group(1).split())))
    return out


def main(argv):
    root = pathlib.Path(__file__).resolve().parent.parent
    if '--root' in argv:
        root = pathlib.Path(argv[argv.index('--root') + 1])
    found = writes(root)
    if '--list' in argv:
        for rel, key in sorted(found):
            print(rel, key)
        return 0
    listed = {(f, k) for f, keys in ALLOWED.items() for k in keys}
    for rel, key in sorted(found - listed):
        print(f'{rel}: preference written under {key}: not in the settings list of '
              'scripts/check_prefs_writes.py. A setting gets a line there; content '
              'goes to the device records.')
    for rel, key in sorted(listed - found):
        print(f'{rel}: {key} is listed and no longer written: remove the line.')
    if found != listed:
        return 1
    print('check_prefs_writes: OK')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
