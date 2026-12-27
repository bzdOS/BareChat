// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:accessibility_tools/accessibility_tools.dart';
import 'package:barechat/barechat/features/dev_overlay.dart';
import 'package:barechat/barechat/perf_trace.dart';
import 'package:barechat/barechat/ui/core_log_overlay.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/features/dev_diagnostics.dart';
import 'package:barechat/barechat/features/locale_fallbacks.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/features/locale_resolution.dart';
import 'package:barechat/barechat/features/motion_prefs.dart';
import 'package:barechat/barechat/features/oled_integration.dart';
import 'package:barechat/barechat/features/quit_shortcut.dart';
import 'package:barechat/barechat/ui/widgets/app_lock_gate.dart';
import 'package:barechat/config/routes.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/config/themes.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/utils/color_value.dart';
import 'package:barechat/widgets/theme_builder.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../utils/custom_scroll_behaviour.dart';

class App extends StatelessWidget {
  final Widget? testWidget;

  const App({super.key, this.testWidget});

  static final GoRouter router = GoRouter(
    routes: AppRoutes.routes,
    // route_push / tap_slow probes (lib/barechat/perf_trace.dart).
    observers: [PerfTrace.navigatorObserver],
    debugLogDiagnostics: true,
    redirect: (context, state) {
      final cfg = router.routerDelegate.currentConfiguration;
      return ignoreForeignUriRedirect(
        state.uri,
        cfg.isEmpty ? null : cfg.uri.toString(),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    return DynamicColorBuilder(
      builder: (lightDynamic, darkDynamic) {
        return ListenableBuilder(
          // Rebuild on app-state changes only. The backend notifies on every
          // sync result (once a second); rebuilding the MaterialApp for each
          // one built a new ThemeData that is not equal to the old one, so
          // every Theme dependent rebuilt and every Scrollable replaced its
          // ScrollPosition: the list's semantics node lost its scroll data
          // and got it back a frame later, twice a second on an idle screen,
          // and Android's uiautomator never saw an idle window. The sync
          // ticks only matter for the unread count in the window title,
          // which [_UnreadTitle] below follows by itself.
          listenable: AppState(),
          builder: (context, _) {
            final appState = AppState();
            final locale = appState.locale.isEmpty
                ? null
                : localeFromStoredCode(appState.locale, L10n.supportedLocales);
            final title = AppSettings.applicationName.value;
            return ThemeBuilder(
              builder: (context, themeMode, primaryColor) {
                // REQ-PLAT-038: honor the system "reduce motion" preference
                // for the single most pervasive animation in the app — the
                // transition played on every screen navigation — by
                // swapping in a PageTransitionsTheme that shows the new
                // route instantly instead of sliding/fading it in.
                final reduceMotion = reduceMotionOf(context);
                // Design system 0.9: colours, fonts and radii come from the
                // generated tokens; the accent the user chose replaces the
                // design's one. Material You is not applied.
                var theme = FluffyThemes.buildTheme(
                  context,
                  Brightness.light,
                  primaryColor,
                );
                var darkTheme = maybeApplyOled(
                  FluffyThemes.buildTheme(
                    context,
                    Brightness.dark,
                    primaryColor,
                  ),
                  Brightness.dark,
                );
                if (reduceMotion) {
                  theme = theme.copyWith(
                    pageTransitionsTheme: noAnimationPageTransitionsTheme,
                  );
                  darkTheme = darkTheme.copyWith(
                    pageTransitionsTheme: noAnimationPageTransitionsTheme,
                  );
                }
                // Debug-only: report what MaterialApp is *actually* handed,
                // alongside the platform brightness that decides which of
                // the two ThemeDatas wins under ThemeMode.system. Values are
                // captured here rather than read from `context` inside the
                // closure, so the provider stays pure and cannot touch a
                // defunct element later (see dev_diagnostics.dart).
                final platformBrightness = MediaQuery.platformBrightnessOf(
                  context,
                );
                final darkWins =
                    themeMode == ThemeMode.dark ||
                    (themeMode == ThemeMode.system &&
                        platformBrightness == Brightness.dark);
                final effectiveTheme = darkWins ? darkTheme : theme;
                DevCtl.instance.register(
                  'app',
                  () => {
                    'themeMode': themeMode.name,
                    'platformBrightness': platformBrightness.name,
                    'darkThemeWins': darkWins,
                    'effectiveBrightness': effectiveTheme.brightness.name,
                    'effectiveSurface': effectiveTheme
                        .colorScheme
                        .surface
                        .hexValue
                        .toRadixString(16),
                    'lightSurface': theme.colorScheme.surface.hexValue
                        .toRadixString(16),
                    'darkSurface': darkTheme.colorScheme.surface.hexValue
                        .toRadixString(16),
                    'reduceMotion': reduceMotion,
                    'locale': locale?.toLanguageTag(),
                    // REQ-THEME-023: whether the PLATFORM offers a Material
                    // You scheme. Report only: the app does not apply it.
                    'dynamicColorAvailable': lightDynamic != null,
                    'dynamicLightPrimary': lightDynamic?.primary.hexValue
                        .toRadixString(16),
                    'dynamicDarkPrimary': darkDynamic?.primary.hexValue
                        .toRadixString(16),
                    'tokenLightPrimary': BCTokens.light.acc.hexValue
                        .toRadixString(16),
                    'tokenDarkPrimary': BCTokens.dark.acc.hexValue
                        .toRadixString(16),
                    'appliedPrimary': effectiveTheme
                        .colorScheme
                        .primary
                        .hexValue
                        .toRadixString(16),
                  },
                );
                // The gate is a LISTENABLE here, not a bool read once: the platform's
                // answer arrives after this widget is built, and a bool read once left
                // the framework's DEBUG ribbon on screen for the rest of the session
                // even in a build told to keep the overlay off.
                return ValueListenableBuilder<bool>(
                  valueListenable: DevOverlay.listenable,
                  builder: (context, overlayAllowed, _) => MaterialApp.router(
                    title: title,
                    // Flutter's own DEBUG ribbon. It is drawn by the framework,
                    // not by `accessibility_tools` (the package has no banner in
                    // it) and not by the splash app's MaterialApp, which already
                    // passed false -- so the chat app's MaterialApp was the one
                    // letting it into every debug build. The audit photographs
                    // debug builds, so a ribbon in the top-right corner is in
                    // frame on every screen. Gated on the switch the overlay
                    // already uses, and deliberately not on the build mode:
                    // audit frames are taken from debug builds, which is exactly
                    // why this flag may not follow the build type.
                    debugShowCheckedModeBanner: overlayAllowed,
                    themeMode: themeMode,
                    locale: locale,
                    theme: theme,
                    darkTheme: darkTheme,
                    scrollBehavior: CustomScrollBehavior(),
                    localizationsDelegates: appLocalizationsDelegates,
                    supportedLocales: L10n.supportedLocales,
                    // REQ-PLAT-002: replace Flutter's default
                    // basicLocaleListResolution with our own defensive
                    // resolution (see resolveAppLocale) so an unusual device
                    // language-list combination (FC #89/#792) can't crash
                    // startup — this callback runs for every locale
                    // resolution, including when [locale] above is a
                    // non-null user override.
                    localeListResolutionCallback: (locales, supported) =>
                        resolveAppLocale(locales, supported.toList()),
                    routerConfig: router,
                    // App lock overlay: same Theme as everything else here, so
                    // it never looks like a bespoke unstyled screen
                    // (REQ-THEME-008/009). REQ-PLAT-012: QuitShortcuts wraps
                    // everything (desktop-only, no-op elsewhere) so Ctrl+Q/
                    // Cmd+Q quits the app regardless of which screen/dialog
                    // currently has focus.
                    // REQ-HARNESS (2026-08-27): a runtime a11y checker
                    // (unlabeled tap targets, undersized tap areas, low
                    // contrast), surfaced live during development instead of
                    // only being caught by a dedicated audit pass — debug-only
                    // per the package's own contract (compiled out of release
                    // builds), same guarantee dev_vmservice.dart's extensions
                    // already give. Innermost wrap so its overlay sits above
                    // AppLockGate/QuitShortcuts and can annotate everything
                    // they render, including themselves.
                    builder: (context, child) => CoreLogOverlayHost(
                      child: QuitShortcuts(
                        child: AppLockGate(
                          child: _UnreadTitle(
                            child: overlayAllowed
                                ? AccessibilityTools(
                                    child: child ?? const SizedBox.shrink(),
                                  )
                                : (child ?? const SizedBox.shrink()),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }
}

/// purpose: Window / task-switcher title with the unread count, refreshed on
///   every sync tick without rebuilding anything but the [Title] itself.
class _UnreadTitle extends StatelessWidget {
  const _UnreadTitle({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final appState = AppState();
    return ListenableBuilder(
      listenable: appState.backend,
      builder: (context, _) {
        // Mirror the launcher badge logic: rooms with new messages,
        // excluding muted ones.
        final unread = appState.backend.rooms.fold<int>(0, (sum, r) {
          if (r.hasNewMessages && !appState.isMuted(r.id)) {
            return sum + r.unreadCount;
          }
          return sum;
        });
        final name = AppSettings.applicationName.value;
        return Title(
          title: unread > 0 ? '$name ($unread)' : name,
          color: Theme.of(context).primaryColor,
          child: child,
        );
      },
    );
  }
}
