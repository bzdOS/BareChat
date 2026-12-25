// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/features/accent_palette.dart';
import 'package:barechat/barechat/features/rtl_page_transitions.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

abstract class FluffyThemes {
  static const double columnWidth = 380.0;

  static const double maxTimelineWidth = columnWidth * 2;

  static const double navRailWidth = 80.0;

  static bool isColumnModeByWidth(double width) =>
      width > columnWidth * 2 + navRailWidth;

  static bool isColumnMode(BuildContext context) =>
      isColumnModeByWidth(MediaQuery.sizeOf(context).width);

  static bool isThreeColumnMode(BuildContext context) =>
      MediaQuery.sizeOf(context).width > FluffyThemes.columnWidth * 3.5;

  static LinearGradient backgroundGradient(BuildContext context, int alpha) {
    final colorScheme = Theme.of(context).colorScheme;
    return LinearGradient(
      begin: Alignment.topCenter,
      colors: [
        colorScheme.primaryContainer.withAlpha(alpha),
        colorScheme.secondaryContainer.withAlpha(alpha),
        colorScheme.tertiaryContainer.withAlpha(alpha),
        colorScheme.primaryContainer.withAlpha(alpha),
      ],
    );
  }

  static const Duration animationDuration = Duration(milliseconds: 250);
  static const Curve animationCurve = Curves.easeInOut;

  /// purpose: the outline of a search field at rest; focus keeps the accent
  /// outline every field has.
  static InputBorder quietFieldBorder(BuildContext context) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(BCTokens.radiusInput),
        borderSide: BorderSide(color: BCPalette.of(context).bd),
      );

  static ThemeData buildTheme(
    BuildContext context,
    Brightness brightness, [
    Color? accent,
  ]) {
    // Design system 0.9: every colour comes from the generated tokens
    // (schema/design_tokens.xml); [accent], the user's own choice, replaces
    // the design's accent shades.
    final isDark = brightness == Brightness.dark;
    final palette = accentedPalette(
      isDark ? BCTokens.dark : BCTokens.light,
      accent,
      brightness,
    );
    final onSecondaryTone = isDark ? palette.bg : palette.sur;
    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: palette.acc,
      onPrimary: palette.accInk,
      primaryContainer: palette.accSoft,
      onPrimaryContainer: palette.acc2,
      secondary: palette.blue,
      onSecondary: onSecondaryTone,
      secondaryContainer: palette.blueSoft,
      onSecondaryContainer: palette.blue,
      tertiary: palette.violet,
      onTertiary: onSecondaryTone,
      tertiaryContainer: palette.violetSoft,
      onTertiaryContainer: palette.violet,
      error: palette.red,
      onError: onSecondaryTone,
      errorContainer: palette.redSoft,
      onErrorContainer: palette.red,
      surface: palette.sur,
      onSurface: palette.ink,
      onSurfaceVariant: palette.ink2,
      outline: palette.bd2,
      outlineVariant: palette.bd,
      shadow: palette.shadow,
      scrim: palette.scrim,
      inverseSurface: palette.ink,
      onInverseSurface: palette.bg,
      // the action on a dark snack bar (the recovery key button) has to read
      inversePrimary: palette.accSoft,
      surfaceTint: Colors.transparent,
      surfaceContainerLowest: palette.bg1,
      surfaceContainerLow: palette.bg,
      surfaceContainer: palette.sur2,
      surfaceContainerHigh: palette.sur2,
      surfaceContainerHighest: palette.sur2,
    );
    final textTheme = const TextTheme(
      displayLarge: BCTokens.display,
      displayMedium: BCTokens.display,
      displaySmall: BCTokens.display,
      headlineLarge: BCTokens.headline,
      headlineMedium: BCTokens.headline,
      headlineSmall: BCTokens.headline,
      titleLarge: BCTokens.title,
      titleMedium: BCTokens.itemTitle,
      titleSmall: BCTokens.label,
      bodyLarge: BCTokens.body,
      bodyMedium: BCTokens.body,
      bodySmall: BCTokens.bodySmall,
      labelLarge: BCTokens.label,
      labelMedium: BCTokens.meta,
      labelSmall: BCTokens.chip,
    ).apply(bodyColor: palette.ink, displayColor: palette.ink);
    final isColumnMode = FluffyThemes.isColumnMode(context);
    // one shape per kind of element, from the radius tokens
    RoundedRectangleBorder rounded(double radius, {BorderSide? side}) =>
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: side ?? BorderSide.none,
        );
    // The compact density of the design is for the desktop layout; on a phone
    // a button keeps a 48 px touch target whatever the platform says.
    final tapTargetSize = isColumnMode ? null : MaterialTapTargetSize.padded;
    final buttonShape = rounded(BCTokens.radiusButton);
    final dividerColor = palette.bd;
    // REQ-THEME-028 (#56): transparent Android navigation bar, offered as a
    // UI variant/setting rather than forced on for everyone. This is only
    // the color/contrast half; the edge-to-edge SystemUiMode half (so
    // content is genuinely drawn behind the bar, not just a see-through bar
    // over unclaimed OS-composited space) lives in
    // lib/barechat/features/edge_to_edge_navbar.dart (EdgeToEdgeNavBar.apply,
    // wired from lib/main.dart alongside this same setting) — see that
    // file's doc comment for why this app's Android build (targetSdk 36) is
    // actually edge-to-edge unconditionally already, and for the resulting
    // nuance that the color values set below don't take effect on Android
    // 16 devices specifically (still functional on Android 15 and below).
    final transparentNavBar = AppState().boolOf(SettingKeys.transparentNavBar);
    return ThemeData(
      visualDensity: VisualDensity.standard,
      useMaterial3: true,
      // REQ-L10N-002: Flutter's own Android default push/pop transition
      // (PredictiveBackPageTransitionsBuilder, falling back to
      // FadeForwardsPageTransitionsBuilder for a normal push/pop) never
      // mirrors its slide offset under a right-to-left Directionality — see
      // lib/barechat/features/rtl_page_transitions.dart's header comment
      // for the full explanation and REQ-L10N-002 for how this was proven. Every other platform's
      // builder is Flutter's own unmodified default (iOS/macOS's
      // CupertinoPageTransitionsBuilder already mirrors correctly;
      // Windows/Linux's ZoomPageTransitionsBuilder has no horizontal slide
      // to mirror in the first place) — spelled out explicitly here rather
      // than only overriding android, so this map can't silently drift from
      // PageTransitionsTheme's own defaults on a future Flutter upgrade.
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: RtlAwarePageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.windows: ZoomPageTransitionsBuilder(),
          TargetPlatform.linux: ZoomPageTransitionsBuilder(),
        },
      ),
      // REQ-THEME-021 / REQ-THEME-041: the text face is Inter, bundled as an
      // app asset (pubspec.yaml's `fonts:` section, assets/fonts/Inter/) so
      // every platform renders the same typeface and nothing is fetched.
      fontFamily: BCTokens.fontText,
      // Material's Linux typography lists Ubuntu, Cantarell, DejaVu and more
      // behind the face, each looked up in the system on the window's thread.
      // A character Inter lacks is still found by the engine's own fallback.
      // Other platforms keep their lists.
      fontFamilyFallback: defaultTargetPlatform == TargetPlatform.linux
          ? const <String>[]
          : null,
      textTheme: textTheme,
      // one layout of surfaces for both themes, as in the design: the work
      // area is sur, the list beside it bg1, the sign-in page bg
      scaffoldBackgroundColor: palette.sur,
      extensions: <ThemeExtension<dynamic>>[palette],
      brightness: brightness,
      colorScheme: colorScheme,
      dividerColor: dividerColor,
      // REQ-THEME-003 (#58): without an explicit ScrollbarThemeData, the
      // Scrollbar Flutter draws for CustomScrollBehavior (desktop/web drag
      // scrollbars, and the thumb shown while scrolling on mobile) falls
      // back to its own hardcoded default styling rather than tracking the
      // app's theme/accent colors. Derive it from colorScheme instead, so
      // it adapts across light, dark, OLED and custom-accent variants.
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.dragged)) {
            return colorScheme.primary;
          }
          if (states.contains(WidgetState.hovered)) {
            return colorScheme.onSurfaceVariant;
          }
          return colorScheme.onSurfaceVariant.withValues(alpha: 0.6);
        }),
        trackColor: WidgetStateProperty.all(
          colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
        ),
        trackBorderColor: WidgetStateProperty.all(Colors.transparent),
        radius: const Radius.circular(BCTokens.radiusPill),
        thickness: WidgetStateProperty.all(8),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          shape: buttonShape,
          iconColor: colorScheme.onSurface,
          disabledIconColor: colorScheme.onSurface,
        ),
      ),
      textSelectionTheme: TextSelectionThemeData(
        selectionColor: colorScheme.onSurface.withAlpha(128),
        selectionHandleColor: colorScheme.secondary,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: palette.sur,
        outlineBorder: BorderSide(color: palette.bd),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(BCTokens.radiusInput),
        ),
        contentPadding: const EdgeInsets.all(12),
      ),
      // the back and close buttons Flutter adds by itself draw the design's icons
      actionIconTheme: ActionIconThemeData(
        backButtonIconBuilder: (_) => const BCIcon(BCIcons.arrowL),
        closeButtonIconBuilder: (_) => const BCIcon(BCIcons.x),
      ),
      chipTheme: ChipThemeData(
        showCheckmark: false,
        // a chosen chip is marked by the accent, as in the design
        selectedColor: colorScheme.primaryContainer,
        iconTheme: IconThemeData(color: colorScheme.primary),
        labelStyle: BCTokens.label.copyWith(
          color: WidgetStateColor.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? colorScheme.onPrimaryContainer
                : colorScheme.onSurfaceVariant,
          ),
        ),
        backgroundColor: colorScheme.surfaceContainer,
        side: BorderSide.none,
        shape: rounded(BCTokens.radiusPill),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        shape: rounded(
          BCTokens.radiusCard,
          side: BorderSide(color: palette.bd),
        ),
      ),
      dialogTheme: DialogThemeData(shape: rounded(BCTokens.radiusCard)),
      bottomSheetTheme: const BottomSheetThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(BCTokens.radiusCard),
          ),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(shape: rounded(BCTokens.radiusCard)),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          shape: WidgetStatePropertyAll(rounded(BCTokens.radiusCard)),
        ),
      ),
      listTileTheme: ListTileThemeData(shape: rounded(BCTokens.radiusRow)),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        shape: rounded(BCTokens.radiusCard),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: buttonShape,
          tapTargetSize: tapTargetSize,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: buttonShape,
          tapTargetSize: tapTargetSize,
        ),
      ),
      appBarTheme: AppBarTheme(
        toolbarHeight: isColumnMode ? 72 : 56,
        surfaceTintColor: isColumnMode ? colorScheme.surface : null,
        backgroundColor: isColumnMode ? colorScheme.surface : null,
        actionsPadding: isColumnMode
            ? const EdgeInsets.symmetric(horizontal: 16.0)
            : null,
        systemOverlayStyle: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: brightness.reversed,
          statusBarBrightness: brightness,
          systemNavigationBarIconBrightness: brightness.reversed,
          systemNavigationBarColor: transparentNavBar
              ? Colors.transparent
              : colorScheme.surface,
          // Android draws its own scrim over a transparent nav bar unless
          // told not to enforce contrast (API 29+; ignored on older
          // versions, where the bar just stays the surface color above).
          systemNavigationBarContrastEnforced: !transparentNavBar,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          side: BorderSide(width: 1, color: colorScheme.primary),
          shape: rounded(
            BCTokens.radiusButton,
            side: BorderSide(color: colorScheme.primary),
          ),
          tapTargetSize: tapTargetSize,
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        strokeCap: StrokeCap.round,
        color: colorScheme.primary,
        refreshBackgroundColor: colorScheme.primaryContainer,
      ),
      // in the dark theme the snack bar is a raised dark plate: the inverted
      // light one glared over the whole design
      snackBarTheme: SnackBarThemeData(
        showCloseIcon: isColumnMode ? true : null,
        behavior: SnackBarBehavior.floating,
        shape: rounded(BCTokens.radiusInput),
        width: isColumnMode ? FluffyThemes.columnWidth * 1.5 : null,
        backgroundColor: isDark ? palette.sur2 : null,
        contentTextStyle: isDark
            ? BCTokens.body.copyWith(color: palette.ink)
            : null,
        actionTextColor: isDark ? palette.acc : null,
        closeIconColor: isDark ? palette.ink : null,
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: colorScheme.secondaryContainer,
          foregroundColor: colorScheme.onSecondaryContainer,
          elevation: 0,
          padding: const EdgeInsets.all(16),
          textStyle: BCTokens.title.copyWith(fontWeight: FontWeight.w500),
          shape: buttonShape,
          tapTargetSize: tapTargetSize,
        ),
      ),
    );
  }
}

extension on Brightness {
  Brightness get reversed =>
      this == Brightness.dark ? Brightness.light : Brightness.dark;
}

extension BubbleColorTheme on ThemeData {
  // REQ-THEME-039: bubbleColor/onBubbleColor used to live here as a
  // "correct-looking" tone-paired pair (light: primary/onPrimary, dark:
  // primaryContainer/onPrimaryContainer) but had zero callers anywhere in
  // lib/ — message_bubble.dart, the only widget that paints message
  // bubbles, has always painted colorScheme.primary/onPrimary directly and
  // never read this extension. The two disagreed in dark mode, and that
  // disagreement was mistaken for a real defect once already: a contrast
  // checker read this extension as authoritative and reported dark-mode
  // bubble text at 1.41:1 when the widget's actual paint was fine. Deleted
  // rather than wired up, since the widget's direct paint is the only thing
  // ~50 call sites across an 8000-line file could plausibly all agree with
  // today, and removing the second, unread answer is what stops a future
  // reader (human or instrument) from trusting the wrong one again. See REQ-THEME-039 for the full history.
  Color get secondaryBubbleColor => HSLColor.fromColor(
    brightness == Brightness.light
        ? colorScheme.tertiary
        : colorScheme.tertiaryContainer,
  ).withSaturation(0.5).toColor();
}
