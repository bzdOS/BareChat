#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Catch duplicate English text under multiple ARB keys.

T3.1a background
-----------------
Four agents extracted ~1620 hardcoded strings into lib/l10n/intl_en.arb in
parallel, without visibility into each other's additions. The result had 80
English texts sitting under more than one key (167 keys total) — measured by
the same case-folded comparison this script performs.

Two flavors, and they matter differently:

  * A NEW key duplicating a pre-existing INHERITED key is actively harmful:
    the 57 inherited locales already translate the old key, so the new key
    ships untranslated even though a correct translation exists. (19 of the
    80 texts, plus 2 more where two already-inherited keys happened to
    duplicate each other and neither had any Dart call site.)
  * Several NEW keys sharing one text waste translator effort (the same
    sentence gets translated up to four times) and drift apart over time,
    but don't orphan anything. (The remaining 61 texts.)

T3.1a consolidated all of them down to one canonical key per text, except for
two pairs kept apart on purpose — see ALLOWED below. This script is the
regression guard: it fails if a NEW duplicate appears (translation work is
about to start, so a repeat of the original mistake would be expensive) and
it fails if an ALLOWED entry's reasoning goes stale (its own two keys
collapse into one text, or the entry stops matching anything).

Why case-folded text, not exact match
--------------------------------------
The four extracting agents did not agree on capitalization consistently
either ('Add to Space' vs 'add to space' never occurred here, but relying on
exact-match would have missed real duplicates that differ only in case, and
undercounted the problem this check exists to catch). Case-insensitive
comparison is deliberately generous — a bare pass, not proof of adequate
translation.

Usage: python3 scripts/check_arb_duplicates.py [--verbose]
Exit 0 = no unexplained duplicates. Exit 1 = at least one.
"""
import json
import os
import sys
from collections import defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TEMPLATE = os.path.join(ROOT, 'lib/l10n/intl_en.arb')

# Deliberately-kept duplicates: identical English text, different keys, kept
# apart because the two call sites don't share a grammatical/UI role and are
# expected to diverge once translated. Each entry is the frozenset of the two
# (or more) keys that are allowed to share text, with the reason a human
# checked and decided to keep them separate.
ALLOWED = {
    frozenset({'hubColumnOpen', 'hubStatusOpen', 'open'}):
        "hubColumnOpen heads the board column (ru 'Открыто'), hubStatusOpen is one task's state (ru 'Открыта'), open is the verb on a button (ru 'Открыть'). Three grammatical forms; the Russian already differs.",
    frozenset({'blocked', 'hubStatusBlocked'}):
        "blocked is the neuter state of a blocked contact (ru 'Заблокировано'), hubStatusBlocked agrees with the feminine hub task (ru 'Заблокирована').",
    frozenset({'done', 'hubColumnDone', 'hubKindDone', 'hubStatusDone'}):
        "done is the button that finishes editing (ru 'Готово'), hubColumnDone heads the board's last column (ru 'Готово', a column and not a button), hubStatusDone is the state of a task (ru 'Сделана'), hubKindDone is the kind of a journal line, written small like the other kinds (ru 'сделано').",
    frozenset({'hubClosedTasks', 'hubStatusClosed'}):
        "hubClosedTasks heads the board column (plural, ru 'Закрытые'), hubStatusClosed is one task's state (ru 'Закрыта').",
    frozenset({'hubOffline', 'presenceOffline'}):
        "hubOffline says this device has no connection to the hub (ru 'Нет связи'), presenceOffline says a person is not online (ru 'Не в сети').",
    frozenset({'agentEffortLow', 'hubPriorityLow'}):
        "agentEffortLow agrees with the reasoning effort (es masculine 'Bajo'), hubPriorityLow with the task priority, feminine in es/it/pt (es 'Baja'), so one shared key would be ungrammatical there.",
    frozenset({'agentEffortMedium', 'hubPriorityMed'}):
        "agentEffortMedium agrees with the reasoning effort (es masculine 'Medio'), hubPriorityMed with the task priority, feminine in es/it/pt (es 'Media'), so one shared key would be ungrammatical there.",
    frozenset({'agentEffortHigh', 'hubPriorityHigh'}):
        "agentEffortHigh agrees with the reasoning effort (es masculine 'Alto'), hubPriorityHigh with the task priority, feminine in es/it/pt (es 'Alta'), so one shared key would be ungrammatical there.",
    frozenset({'chatViewUnmuteItem', 'messageAudioUnmute'}):
        "chatViewUnmuteItem is the room menu item that turns room "
        "NOTIFICATIONS back on (ru 'Включить уведомления'). "
        "messageAudioUnmute is the tooltip of the audio player's speaker "
        "button that turns the SOUND back on (ru 'Включить звук'). Same "
        "English word, different object; the Russian already differs.",
    frozenset({'mute', 'messageAudioMute'}):
        "mute is the notifications action; messageAudioMute is the audio "
        "player's speaker button (ru 'Выключить звук'). Same English word, "
        "different object; the Russian already differs.",
    frozenset({'agentMcpCall', 'notificationRuleCall'}):
        "agentMcpCall is a VERB on the button that runs an MCP tool from "
        "the agent contact's tool list (ru 'Вызвать'). notificationRuleCall "
        "is the NOUN naming the voice/video-call push rule in the "
        "notification settings (ru 'Звонок'). Same English word, different "
        "part of speech; translations already differ.",
    frozenset({'agentEffortAuto', 'notificationSoundDefault'}):
        "agentEffortAuto is one option of the agent's reasoning-effort "
        "picker (no explicit effort sent to the provider). "
        "notificationSoundDefault is the system notification sound choice. "
        "Different settings screens and different meanings that will "
        "diverge in languages with grammatical gender/agreement.",
    frozenset({'userSettingsDisplayNameLabel', 'userSettingsDisplayNameWhatOthersSee'}):
        "userSettingsDisplayNameLabel is the floating label of the name "
        "text input. userSettingsDisplayNameWhatOthersSee is the section "
        "heading above that input in the user settings screen. Same "
        "English words, different widget role (input label versus "
        "section header); the two are translated independently.",
    frozenset({'roomDirectoryFallbackName', 'roomSettingsRoomLabel'}):
        "roomDirectoryFallbackName stands in for a room's proper NAME (the "
        "fallback display name for an unnamed room, and the '@room' "
        "mention-suggestion category word) -- it behaves like a name/"
        "category token. roomSettingsRoomLabel is a plain section-caption "
        "heading in the room settings edit form -- a static label, not a "
        "name substitute. Same English word, different noun role.",
    frozenset({'backupEnableButton', 'backupEnableLabel'}):
        "backupEnableButton is the literal clickable button text (standalone "
        "imperative). backupEnableLabel is passed as ErrorHandler."
        "tryOrSnack's `label` argument and gets interpolated as "
        "'$label: $e' (lib/barechat/ui/utils.dart) -- it is a sentence "
        "fragment embedded ahead of an error message, not a standalone "
        "phrase, and needs to read correctly in that position after "
        "translation.",
    frozenset({'chatListJoinRoomButton', 'chatViewCmdJoinDesc'}):
        "chatListJoinRoomButton is the chat list's own call-to-action "
        "button label ('Join a Room', title case) for the empty-state "
        "prompt. chatViewCmdJoinDesc is a slash-command help description "
        "('Join a room', sentence case) shown next to '/join #room:server' "
        "in the in-chat command list -- a different grammatical role (a "
        "verb-phrase description, not a standalone imperative button) with "
        "its own capitalization convention, so the two are expected to "
        "diverge once translated rather than share a key.",
    frozenset({'chatListJoinRoomMenuItem', 'joinRoom'}):
        "chatListJoinRoomMenuItem is the chat list's overflow-menu item "
        "label ('Join Room', title case, matching its sibling menu items "
        "New DM/New Group/New Space). joinRoom is used as a stand-alone "
        "sentence-case label elsewhere ('Join room'). Same reasoning as "
        "chatListJoinRoomButton/chatViewCmdJoinDesc above: different UI "
        "role and capitalization convention.",
    frozenset({'chatListNewSpaceMenuItem', 'createNewSpace'}):
        "chatListNewSpaceMenuItem is the chat list's overflow-menu item "
        "label ('New Space', title case, matching its sibling menu items "
        "New DM/New Group). createNewSpace is a sentence-case label used "
        "elsewhere ('New space'). Different UI role and capitalization "
        "convention, expected to diverge in translation.",
    frozenset({'chatViewLabelLiveLocation', 'chatViewLiveLocationBadge'}):
        "chatViewLabelLiveLocation is a sentence-case label embedded in an "
        "interpolated error message ('Couldn't share live location: "
        "$error') in chat_view.dart -- a sentence fragment, not a "
        "standalone phrase. chatViewLiveLocationBadge is the small ALL-CAPS "
        "badge shown on an active live-location message bubble in "
        "message_bubble.dart -- the caps are baked into the string itself "
        "(matching this project's existing convention for short badges, "
        "e.g. chatListPendingBadge='PENDING'), a different grammatical/"
        "visual role expected to diverge once translated.",
    frozenset({'report', 'chatViewReportAction'}):
        "report is the lowercase confirm button on the report-message "
        "dialog in chat_view.dart, read as a continuation of the dialog's "
        "own sentence ('Report this message?' / [cancel] [report]). "
        "chatViewReportAction is the long-press context menu's title-case "
        "item label ('Report') in message_bubble.dart, matching its "
        "sibling menu items (Translate/Forward/Delete). Different UI role "
        "and capitalization convention, expected to diverge in "
        "translation.",
    frozenset({'stickers', 'chatInputStickersTooltip'}):
        "stickers is the sticker manager's own screen/section title "
        "(sticker_manager.dart). chatInputStickersTooltip is the tooltip "
        "on the composer's sticker-picker button (chat_input.dart). Both "
        "name the same single concept with no surrounding sentence to "
        "diverge against -- a screen title and a button tooltip for the "
        "same feature are expected to read identically once translated, "
        "unlike the other entries here where a differing grammatical role "
        "changes the wording.",
    frozenset({'userSettingsSwitchAccount', 'chatListSwitchAccountTooltip'}):
        "userSettingsSwitchAccount is the button label in the account "
        "settings screen (user_settings.dart). chatListSwitchAccountTooltip "
        "is the tooltip on the chat list's switch-account icon "
        "(chat_list.dart). Same reasoning as stickers/"
        "chatInputStickersTooltip above: a plain action name with no "
        "sentence context, correctly identical in translation rather than "
        "an accidental collision.",
}


def messages(arb: dict) -> dict:
    return {k: v for k, v in arb.items()
            if not k.startswith('@') and isinstance(v, str)}


def main() -> int:
    verbose = '--verbose' in sys.argv

    try:
        with open(TEMPLATE, encoding='utf-8') as fh:
            arb = json.load(fh)
    except (OSError, json.JSONDecodeError) as err:
        print(f'check_arb_duplicates: cannot read the template '
              f'{os.path.relpath(TEMPLATE, ROOT)}: {err}')
        return 2

    msgs = messages(arb)
    if not msgs:
        print('check_arb_duplicates: template has no messages — refusing to '
              'report a vacuous pass.')
        return 2

    by_text = defaultdict(list)
    for key, text in msgs.items():
        by_text[text.strip().lower()].append(key)

    dup_groups = {text: sorted(keys) for text, keys in by_text.items()
                  if len(keys) > 1}

    unexplained = {}
    matched_allowed = set()
    for text, keys in dup_groups.items():
        fs = frozenset(keys)
        if fs in ALLOWED:
            matched_allowed.add(fs)
            continue
        unexplained[text] = keys

    stale = [keys for keys in ALLOWED if keys not in matched_allowed]

    n_texts = len(msgs)
    print(f'check_arb_duplicates: {n_texts} messages checked — '
          f'{len(dup_groups)} texts shared by >1 key, '
          f'{len(unexplained)} unexplained.')

    if unexplained:
        print('\nUNEXPLAINED duplicates — same English text under multiple '
              'keys:')
        for text, keys in sorted(unexplained.items(), key=lambda x: -len(x[1])):
            shown = text if verbose else text[:60]
            print(f'  {shown!r} -> {keys}')
        print('  -> pick one canonical key, repoint the Dart call sites at '
              'it, delete the rest. If the duplication is deliberate '
              '(different grammatical role / context that will diverge in '
              'translation), add it to ALLOWED above with a concrete reason.')

    if stale:
        print('\nSTALE allowlist entries — no longer duplicated (or no '
              'longer both present):')
        for keys in stale:
            print(f'  {sorted(keys)}')
        print('  -> remove the entry; the duplication it excused is gone.')

    if unexplained or stale:
        return 1

    print('OK: no unexplained ARB duplicates.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
