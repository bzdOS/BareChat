// GENERATED — do not edit, run python3 scripts/gen_schema.py
//
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:flutter_test/flutter_test.dart';

abstract final class LoginFinders {
  static Finder get homeserver =>
      find.bySemanticsIdentifier(LoginIds.homeserver);
  static Finder get homeserverByKey => find.byKey(LoginKeys.homeserver);
  static Finder get username => find.bySemanticsIdentifier(LoginIds.username);
  static Finder get usernameByKey => find.byKey(LoginKeys.username);
  static Finder get password => find.bySemanticsIdentifier(LoginIds.password);
  static Finder get passwordByKey => find.byKey(LoginKeys.password);
  static Finder get staySignedIn =>
      find.bySemanticsIdentifier(LoginIds.staySignedIn);
  static Finder get signIn => find.bySemanticsIdentifier(LoginIds.signIn);
  static Finder get signInByKey => find.byKey(LoginKeys.signIn);
  static Finder get forgotPassword =>
      find.bySemanticsIdentifier(LoginIds.forgotPassword);
  static Finder get register => find.bySemanticsIdentifier(LoginIds.register);
}

abstract final class ChatlistFinders {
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
  static Finder get roomRow => find.bySemanticsIdentifier(ChatlistIds.roomRow);
}

abstract final class ChatFinders {
  static Finder get messageList =>
      find.bySemanticsIdentifier(ChatIds.messageList);
  static Finder get messageBubble =>
      find.bySemanticsIdentifier(ChatIds.messageBubble);
}
