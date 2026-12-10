// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:ui';

import 'package:barechat/barechat/generated/design_tokens.g.dart';

abstract class AppConfig {
  // Not const: a BCPalette field read is not a Dart constant expression.
  static final Color primaryColor = BCTokens.light.acc;

  static final Color chatColor = primaryColor;
  static const double messageFontSize = 16.0;
  static const bool allowOtherHomeservers = true;
  static const bool enableRegistration = true;
  static const bool hideTypingUsernames = false;

  static const String inviteLinkPrefix = 'https://matrix.to/#/';
  static const String deepLinkPrefix = 'im.barechat://chat/';
  static const String schemePrefix = 'matrix:';
  static const String pushNotificationsChannelId = 'barechat_push';
  static const String pushNotificationsAppId = 'chat.barechat.barechat';
  static const double borderRadius = 18.0;
  static const double spaceBorderRadius = 11.0;
  static const double columnWidth = 360.0;

  static const String enablePushTutorial =
      'https://fluffychat.im/faq/#push_without_google_services';
  static const String encryptionTutorial =
      'https://fluffychat.im/faq/#how_to_use_end_to_end_encryption';
  static const String startChatTutorial =
      'https://fluffychat.im/faq/#how_do_i_find_other_users';
  static const String howDoIGetStickersTutorial =
      'https://fluffychat.im/faq/#how_do_i_get_stickers';
  static const String appId = 'im.barechat.BareChat';
  static const String appOpenUrlScheme = 'im.barechat';
  // REQ-AUTH-001/009/017: appSsoUrlScheme ('im.barechat.auth', for the
  // flutter_web_auth_2 plugin) used to live here but was dead — never
  // referenced anywhere, and not even the scheme the app's real SSO
  // callback uses. Removed rather than left as misleading dead code: the
  // actual working SSO redirect is `im.barechat://login-callback` (a second
  // intent-filter/host on the app's own already-registered `im.barechat`
  // scheme — see lib/barechat/features/deep_links.dart and
  // lib/barechat/ui/login.dart's `_ssoLogin`/`_handleSsoCallback`), which
  // needs no separate constant or plugin.

  static const String sourceCodeUrl = 'https://github.com/bzdOS/BareChat';
  static const String supportUrl = 'https://github.com/bzdOS/BareChat/issues';
  static const String changelogUrl =
      'https://github.com/bzdOS/BareChat/releases';
  static const String helpUrl = 'https://github.com/bzdOS/BareChat/discussions';
  static const String websiteUrl = 'https://github.com/bzdOS/BareChat';

  static const Set<String> defaultReactions = {'👍', '❤️', '😂', '😮', '😢'};

  static final Uri newIssueUrl = Uri(
    scheme: 'https',
    host: 'github.com',
    path: '/bzdOS/BareChat/issues/new',
  );

  static final Uri homeserverList = Uri(
    scheme: 'https',
    host: 'raw.githubusercontent.com',
    path: 'krille-chan/fluffychat/refs/heads/main/recommended_homeservers.json',
  );

  static const String mainIsolatePortName = 'main_isolate';
  static const String pushIsolatePortName = 'push_isolate';
  static const String pushHelperCrashReportKey = 'push_helper_crash_report';

  /// REQ-FIND-007: Tenor GIF search API key. Unset (empty) by default —
  /// deliberately never hardcoded here, since this file ships in the
  /// public source tree and a real key wouldn't work for other
  /// deployments anyway. With no key configured, GIF search fails
  /// gracefully to an "unavailable" state (see TenorGifService /
  /// BCGifSearchSheet) instead of making a doomed network call.
  ///
  /// Set at build time, e.g.:
  ///   flutter run --dart-define=TENOR_API_KEY=your_key_here
  /// A free-tier key can be requested at
  /// https://developers.google.com/tenor/guides/quickstart — the same
  /// provider Element uses for its own GIF picker.
  static const String tenorApiKey = String.fromEnvironment('TENOR_API_KEY');
}
