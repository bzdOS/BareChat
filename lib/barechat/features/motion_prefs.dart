// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_MOTION_PREFS
/// purpose: Respect the system "reduce motion"/disable-animations
/// accessibility preference (REQ-PLAT-038) AND the app's own in-app
/// "Reduce animations" toggle (REQ-THEME-015, `theme_settings.dart`'s
/// `_setReduceAnimations`/AppState key `reduceAnimations`) app-wide.
/// intent: `MediaQueryData.disableAnimations` already reflects the OS
/// setting on every platform BareChat ships on (iOS "Reduce Motion",
/// Android "Remove animations", GNOME/GTK's animations toggle on Linux,
/// Windows' "Show animations" setting) — Flutter reads it from the platform
/// automatically, nothing app-specific to detect here.
/// [reduceMotionOf] is the single choke point every animated surface in
/// this app already checks before animating (page transitions in
/// fluffy_chat_app.dart, image_preview.dart's zoom/pan, the typing-dots and
/// message-list scroll-duration logic in chat_view.dart/message_bubble.dart)
/// — ORing in the app-level setting here, rather than threading a second
/// condition through every one of those call sites individually, makes the
/// in-app "Reduce animations" toggle affect all of them at once for free.
/// END_MOTION_PREFS
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter/material.dart';

/// True when the system has asked for reduced/no motion, OR the user has
/// turned on the in-app "Reduce animations" setting. Safe to call before a
/// [MediaQuery] ancestor exists (treats that half as false rather than
/// throwing), since a couple of call sites (e.g. the pre-backend splash
/// screen) may run before the main [MaterialApp] is mounted.
bool reduceMotionOf(BuildContext context) =>
    (MediaQuery.maybeOf(context)?.disableAnimations ?? false) ||
    AppState().boolOf(SettingKeys.reduceAnimations);

/// A [PageTransitionsBuilder] that shows/hides routes instantly, with no
/// slide/fade — used for every platform's [PageTransitionsTheme] when
/// [reduceMotionOf] is true, so the most visible, most frequently
/// experienced animation in the app (navigating between screens) actually
/// responds to the system preference instead of always sliding/fading in.
class NoAnimationPageTransitionsBuilder extends PageTransitionsBuilder {
  const NoAnimationPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return child;
  }
}

/// A [PageTransitionsTheme] mapping every platform to
/// [NoAnimationPageTransitionsBuilder] — swapped in for the app's normal
/// theme's page-transitions theme when [reduceMotionOf] is true.
final PageTransitionsTheme noAnimationPageTransitionsTheme =
    PageTransitionsTheme(
      builders: {
        for (final platform in TargetPlatform.values)
          platform: const NoAnimationPageTransitionsBuilder(),
      },
    );
