// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/features/dev_diagnostics.dart';
import 'package:barechat/utils/color_value.dart';
import 'package:collection/collection.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ThemeBuilder extends StatefulWidget {
  final Widget Function(
    BuildContext context,
    ThemeMode themeMode,
    Color? primaryColor,
  )
  builder;

  final String themeModeSettingsKey;
  final String primaryColorSettingsKey;

  const ThemeBuilder({
    required this.builder,
    this.themeModeSettingsKey = 'theme_mode',
    this.primaryColorSettingsKey = 'primary_color',
    super.key,
  });

  @override
  State<ThemeBuilder> createState() => ThemeController();
}

class ThemeController extends State<ThemeBuilder> {
  SharedPreferences? _sharedPreferences;
  ThemeMode? _themeMode;
  Color? _primaryColor;

  /// Exactly what [_loadData] last read out of preferences, kept verbatim
  /// (never coerced to a default) so a state dump can distinguish "key
  /// absent" from "key present but blank" — see dev_diagnostics.dart.
  String? _rawThemeModeAtLoad;
  bool _loadRan = false;

  ThemeMode get themeMode => _themeMode ?? ThemeMode.system;

  Color? get primaryColor => _primaryColor;

  static ThemeController of(BuildContext context) =>
      Provider.of<ThemeController>(context, listen: false);

  Future<void> _loadData(_) async {
    final preferences = _sharedPreferences ??=
        await SharedPreferences.getInstance();

    final rawThemeMode = preferences.getString(widget.themeModeSettingsKey);
    final rawColor = preferences.getInt(widget.primaryColorSettingsKey);

    setState(() {
      _rawThemeModeAtLoad = rawThemeMode;
      _loadRan = true;
      _themeMode = ThemeMode.values.singleWhereOrNull(
        (value) => value.name == rawThemeMode,
      );
      _primaryColor = rawColor == null ? null : Color(rawColor);
    });

    bcDebug('theme', {
      'event': 'loaded',
      'key': widget.themeModeSettingsKey,
      'raw': DevCtl.describe(rawThemeMode),
      'resolved': _themeMode?.name,
      'effective': themeMode.name,
    });
  }

  Future<bool> setThemeMode(ThemeMode newThemeMode) async {
    final previous = _themeMode;
    setState(() => _themeMode = newThemeMode);
    final preferences = _sharedPreferences ??=
        await SharedPreferences.getInstance();
    final stored = await preferences.setString(
      widget.themeModeSettingsKey,
      newThemeMode.name,
    );
    if (!stored && mounted) setState(() => _themeMode = previous);
    return stored;
  }

  Future<bool> setPrimaryColor(Color? newPrimaryColor) async {
    final previous = _primaryColor;
    setState(() => _primaryColor = newPrimaryColor);
    final preferences = _sharedPreferences ??=
        await SharedPreferences.getInstance();
    final stored = newPrimaryColor == null
        ? await preferences.remove(widget.primaryColorSettingsKey)
        : await preferences.setInt(
            widget.primaryColorSettingsKey,
            newPrimaryColor.hexValue,
          );
    if (!stored && mounted) setState(() => _primaryColor = previous);
    return stored;
  }

  @override
  void initState() {
    WidgetsBinding.instance.addPostFrameCallback(_loadData);
    DevCtl.instance.register(
      'theme',
      () => {
        'settingsKey': widget.themeModeSettingsKey,
        'loadRan': _loadRan,
        'rawAtLoad': DevCtl.describe(_rawThemeModeAtLoad),
        'explicitThemeMode': _themeMode?.name,
        'effectiveThemeMode': themeMode.name,
        'primaryColor': _primaryColor?.hexValue.toRadixString(16),
      },
    );
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return Provider(
      create: (_) => this,
      child: DynamicColorBuilder(
        builder: (light, _) =>
            widget.builder(context, themeMode, primaryColor ?? light?.primary),
      ),
    );
  }
}
