// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:flutter_test/flutter_test.dart';

/// An icon of the design on screen, as [CommonFinders.byIcon] finds a font one.
Finder findGlyph(BCGlyph glyph) =>
    find.byWidgetPredicate((w) => w is BCIcon && w.glyph == glyph);
