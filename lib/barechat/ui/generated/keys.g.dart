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
  static const staySignedIn = 'login.stay-signed-in';
  static const signIn = 'login.sign-in';
  static const forgotPassword = 'login.forgot-password';
  static const register = 'login.register';
}

abstract final class LoginKeys {
  static const homeserver = ValueKey<String>('login_homeserver_field');
  static const username = ValueKey<String>('login_username_field');
  static const password = ValueKey<String>('login_password_field');
  static const signIn = ValueKey<String>('login_sign_in_button');
}

abstract final class ChatlistIds {
  static const popupRoomOptions = 'chatlist.popup-room-options';
  static const menuJoinRoom = 'chatlist.menu-join-room';
  static const menuNewDm = 'chatlist.menu-new-dm';
  static const menuNewGroup = 'chatlist.menu-new-group';
  static const menuNewSpace = 'chatlist.menu-new-space';
  static const menuHideEmpty = 'chatlist.menu-hide-empty';
  static const menuManualOrder = 'chatlist.menu-manual-order';
  static const roomPreview = 'chatlist.room-preview';
  static const roomRow = 'chatlist.room-row';
}

abstract final class ChatlistKeys {
  static const popupRoomOptions =
      ValueKey<String>('chatlist_popup_room_options');
  static const menuJoinRoom = ValueKey<String>('chatlist_menu_join_room');
  static const menuNewDm = ValueKey<String>('chatlist_menu_new_dm');
  static const menuNewGroup = ValueKey<String>('chatlist_menu_new_group');
  static const menuNewSpace = ValueKey<String>('chatlist_menu_new_space');
  static const menuHideEmpty = ValueKey<String>('chatlist_menu_hide_empty');
  static const menuManualOrder = ValueKey<String>('chatlist_menu_manual_order');
}

abstract final class ChatIds {
  static const messageList = 'chat.message-list';
  static const messageBubble = 'chat.message-bubble';
}
