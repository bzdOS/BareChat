// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:barechat/barechat/ui/open_media.dart';
import 'package:barechat/barechat/features/open_external.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../config/app_config.dart';

abstract class PlatformInfos {
  static bool get isWeb => kIsWeb;
  static bool get isLinux => !kIsWeb && Platform.isLinux;
  static bool get isWindows => !kIsWeb && Platform.isWindows;
  static bool get isMacOS => !kIsWeb && Platform.isMacOS;
  static bool get isIOS => !kIsWeb && Platform.isIOS;
  static bool get isAndroid => !kIsWeb && Platform.isAndroid;

  static bool get isCupertinoStyle => isIOS || isMacOS;

  static bool get isMobile => isAndroid || isIOS;

  /// For desktops which don't support ChachedNetworkImage yet
  static bool get isBetaDesktop => isWindows || isLinux;

  static bool get isDesktop => isLinux || isWindows || isMacOS;

  static bool get usesTouchscreen => !isMobile;

  static bool get supportsVideoPlayer =>
      PlatformInfos.isAndroid ||
      PlatformInfos.isIOS ||
      PlatformInfos.isWeb ||
      PlatformInfos.isLinux;

  static bool get supportsCustomImageResizer =>
      PlatformInfos.isWeb || PlatformInfos.isMobile;

  /// Web could also record in theory but currently creates broken opus
  static bool get platformCanRecord => (isMobile || isMacOS || isLinux);

  static bool get supportsAppLock =>
      supportsAppLockOverride ?? (isMobile || isMacOS);

  @visibleForTesting
  static bool? supportsAppLockOverride;

  static String get appDisplayName =>
      '${AppSettings.applicationName.value} ${isWeb ? 'web' : Platform.operatingSystem}${kReleaseMode ? '' : 'Debug'}';

  static Future<String> getVersion() async {
    var version = kIsWeb ? 'Web' : 'Unknown';
    try {
      version = (await PackageInfo.fromPlatform()).version;
    } catch (_) {}
    return version;
  }

  static Future<void> showDialog(BuildContext context) async {
    final l10n = L10n.of(context);
    final version = await PlatformInfos.getVersion();
    if (!context.mounted) return;
    showAboutDialog(
      context: context,
      children: [
        Text(l10n.versionWithNumber(version)),
        TextButton.icon(
          onPressed: () => sayIfNotOpened(
            context,
            openOutside(Uri.parse(AppConfig.sourceCodeUrl)),
          ),
          icon: const Icon(Icons.source_outlined),
          label: Text(l10n.sourceCode),
        ),
        // T0.2 seam-2 fix: these two buttons used to navigate (via
        // context.go) to the paths "/logs" and "/configs" — routes
        // inherited from upstream FluffyChat that were never ported to
        // lib/config/routes.dart (no BareChat screen implements either).
        // Tapping either button hit go_router's unknown-route error page.
        // Removed rather than stubbing in routes, since there is no
        // log-viewer/advanced-config screen in this codebase to route to —
        // restoring the feature is a product decision, not a reachability
        // fix.
      ],
      applicationIcon: ClipRRect(
        // The icon of the design: the corner radius is 22.5% of the side.
        borderRadius: BorderRadius.circular(64 * 0.225),
        child: Image.asset(
          './assets/logo/mini/logo_mini.png',
          width: 64,
          height: 64,
        ),
      ),
      applicationName: AppSettings.applicationName.value,
    );
  }
}
