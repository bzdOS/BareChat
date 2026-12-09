// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_MAYBE_L10N
/// purpose: The localisations of a widget's tree, or null where there are none
/// (a widget hosted bare in a test, an overlay built above the app's
/// localisations), so a reusable widget can name its labels from l10n and fall
/// back to English there instead of throwing like [L10n.of].
// END_MAYBE_L10N
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/widgets.dart';

L10n? maybeL10n(BuildContext context) => Localizations.of<L10n>(context, L10n);
