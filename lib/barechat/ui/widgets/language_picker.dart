// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_LANGUAGE_PICKER
// purpose: The dropdown that chooses the app's language.
// intent: Language names and the unreviewed badge are never scaled to fit: a
//   menu row takes a second line, the closed button says the name alone.
// contract: BCLanguagePicker(value, onChanged) offers the system language and
//   every shipped locale; an empty string stands for the system language.
// END_LANGUAGE_PICKER
import 'package:barechat/barechat/features/locale_names.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:barechat/barechat/ui/widgets/locale_review_badge.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

/// Wide enough for a language name and its badge on one line.
const double _menuWidth = 280;

const String _system = 'system';

class BCLanguagePicker extends StatelessWidget {
  final String value;
  final ValueChanged<String> onChanged;

  const BCLanguagePicker({
    super.key,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return DropdownButton<String>(
      icon: const BCIcon(BCIcons.chevD),
      isExpanded: true,
      // the rows choose their own height, so a badge can take a second line
      itemHeight: null,
      menuWidth: _menuWidth,
      value: value.isEmpty ? _system : value,
      selectedItemBuilder: (_) => [
        for (final name in [
          l10n.systemTheme,
          ...L10n.supportedLocales.map(localeNativeName),
        ])
          Container(
            constraints: const BoxConstraints(
              minHeight: kMinInteractiveDimension,
            ),
            alignment: AlignmentDirectional.centerStart,
            child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
      ],
      // REQ-L10N-001: offer every locale BareChat ships a translation for, not
      // just System/English/Russian — labeled with each language's own native
      // name so a user can find it without already reading English.
      // REQ-L10N-005: every locale translates 100% of the template's keys, but
      // that was produced by translation agents, not reviewed by a speaker —
      // LocaleReviewBadge marks the ones nobody has read yet so the picker
      // doesn't show them identically to a genuinely reviewed one.
      items: [
        DropdownMenuItem(value: _system, child: Text(l10n.systemTheme)),
        for (final l in L10n.supportedLocales)
          DropdownMenuItem(
            value: l.toString(),
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(localeNativeName(l)),
                LocaleReviewBadge(locale: l),
              ],
            ),
          ),
      ],
      onChanged: (v) {
        if (v != null) onChanged(v == _system ? '' : v);
      },
    );
  }
}
