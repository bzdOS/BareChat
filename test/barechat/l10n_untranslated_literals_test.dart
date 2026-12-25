// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Labels that were English literals in the widgets now come from l10n: a
// Russian run shows them in Russian, with the right plural form of a duration,
// and a widget hosted without localisations still shows its English label.
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/barechat/ui/widgets/pin_pad.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _ru(Widget child) => MaterialApp(
  locale: const Locale('ru'),
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: Scaffold(body: child),
);

void main() {
  test('a self-destruct duration takes the Russian plural form', () async {
    final ru = await L10n.delegate.load(const Locale('ru'));
    expect(selfDestructDurationLabel(const Duration(hours: 1), ru), '1 час');
    expect(selfDestructDurationLabel(const Duration(hours: 2), ru), '2 часа');
    expect(selfDestructDurationLabel(const Duration(hours: 5), ru), '5 часов');
    expect(selfDestructDurationLabel(const Duration(hours: 21), ru), '21 час');
    expect(selfDestructDurationLabel(const Duration(minutes: 1), ru), '1 минута');
    expect(selfDestructDurationLabel(const Duration(minutes: 3), ru), '3 минуты');
    expect(selfDestructDurationLabel(const Duration(seconds: 30), ru), '30 секунд');
    expect(selfDestructDurationLabel(const Duration(days: 7), ru), '7 дней');
  });

  test('without localisations the duration label stays the English one', () {
    expect(selfDestructDurationLabel(const Duration(hours: 2)), '2 hours');
  });

  test('every new key is in both languages and the Russian one is not the English one', () async {
    final en = await L10n.delegate.load(const Locale('en'));
    final ru = await L10n.delegate.load(const Locale('ru'));
    final pairs = <String, (String, String)>{
      'chatListFolderNameLabel': (en.chatListFolderNameLabel, ru.chatListFolderNameLabel),
      'chatListRoomIdOrAliasLabel': (en.chatListRoomIdOrAliasLabel, ru.chatListRoomIdOrAliasLabel),
      'chatListSpaceCreated': (en.chatListSpaceCreated('A'), ru.chatListSpaceCreated('A')),
      'chatListPreviewRoom': (en.chatListPreviewRoom('A'), ru.chatListPreviewRoom('A')),
      'chatListSwitchAccountFailed': (en.chatListSwitchAccountFailed, ru.chatListSwitchAccountFailed),
      'hideRoomListSidebarTooltip': (en.hideRoomListSidebarTooltip, ru.hideRoomListSidebarTooltip),
      'composerEditImageTooltip': (en.composerEditImageTooltip, ru.composerEditImageTooltip),
      'composerRemoveAttachmentTooltip': (en.composerRemoveAttachmentTooltip, ru.composerRemoveAttachmentTooltip),
      'selfDestructTurnOffTooltip': (en.selfDestructTurnOffTooltip, ru.selfDestructTurnOffTooltip),
      'selfDestructDisappearsAfter': (en.selfDestructDisappearsAfter('1 hour'), ru.selfDestructDisappearsAfter('1 час')),
      'chatListItemInFolder': (en.chatListItemInFolder('F'), ru.chatListItemInFolder('F')),
      'newSpaceNameLabel': (en.newSpaceNameLabel, ru.newSpaceNameLabel),
      'fieldRequiredHint': (en.fieldRequiredHint, ru.fieldRequiredHint),
      'emojiPickerClearRecent': (en.emojiPickerClearRecent, ru.emojiPickerClearRecent),
      'gifPickFileInstead': (en.gifPickFileInstead, ru.gifPickFileInstead),
      'gifSearchHint': (en.gifSearchHint, ru.gifSearchHint),
      'audioVolumeTooltip': (en.audioVolumeTooltip(50), ru.audioVolumeTooltip(50)),
      'pinPadDeleteDigit': (en.pinPadDeleteDigit, ru.pinPadDeleteDigit),
      'recentFilesBrowse': (en.recentFilesBrowse, ru.recentFilesBrowse),
      'recentFilesSearchHint': (en.recentFilesSearchHint, ru.recentFilesSearchHint),
      'recentFilesRemove': (en.recentFilesRemove, ru.recentFilesRemove),
      'hideSpacesSidebarTooltip': (en.hideSpacesSidebarTooltip, ru.hideSpacesSidebarTooltip),
      'storiesAddYourStory': (en.storiesAddYourStory, ru.storiesAddYourStory),
      'selfDestructMenuOff': (en.selfDestructMenuOff, ru.selfDestructMenuOff),
      'selfDestructMenuOn': (en.selfDestructMenuOn('1 hour'), ru.selfDestructMenuOn('1 час')),
      'selfDestructBarText': (en.selfDestructBarText('1 hour'), ru.selfDestructBarText('1 час')),
      'chatListRoomRemovedFromFolder': (en.chatListRoomRemovedFromFolder('R'), ru.chatListRoomRemovedFromFolder('R')),
      'chatListRoomMovedToFolder': (en.chatListRoomMovedToFolder('R', 'F'), ru.chatListRoomMovedToFolder('R', 'F')),
      'selfDestructCopiesMayRemainNote': (en.selfDestructCopiesMayRemainNote, ru.selfDestructCopiesMayRemainNote),
      'newSpaceExplainer': (en.newSpaceExplainer, ru.newSpaceExplainer),
    };
    for (final e in pairs.entries) {
      expect(e.value.$1, isNotEmpty, reason: e.key);
      expect(e.value.$2, isNotEmpty, reason: e.key);
      expect(e.value.$2, isNot(e.value.$1), reason: '${e.key}: the Russian text is the English one');
    }
  });

  testWidgets('the self-destruct bar speaks Russian in a Russian run', (t) async {
    await t.pumpWidget(_ru(BCSelfDestructBar(duration: const Duration(hours: 2), onCancel: () {})));
    await t.pumpAndSettle();
    expect(find.text('Самоуничтожение: исчезнет через 2 часа после отправки'), findsOneWidget);
    expect(find.byTooltip('Выключить самоуничтожение'), findsOneWidget);
    expect(find.textContaining('Self-destruct'), findsNothing);
  });

  testWidgets('the PIN pad names its delete key in Russian, and in English without localisations', (t) async {
    await t.pumpWidget(_ru(PinPad(length: 1, maxLength: 4, onDigit: (_) {}, onBackspace: () {})));
    await t.pumpAndSettle();
    expect(find.byTooltip('Удалить цифру'), findsOneWidget);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PinPad(length: 1, maxLength: 4, onDigit: (_) {}, onBackspace: () {}))));
    await t.pumpAndSettle();
    expect(find.byTooltip('Delete digit'), findsOneWidget);
  });
}
