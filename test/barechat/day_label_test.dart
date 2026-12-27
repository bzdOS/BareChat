// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: test/barechat/day_label_test
// purpose: The day between two messages is written as the locale writes it, with
//   the year only when it is not this one.
// END_AI_HEADER
import 'package:barechat/barechat/ui/widgets/day_divider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:flutter/widgets.dart';

void main() {
  setUpAll(initializeDateFormatting);

  test('a day of this year is named by day and month, an older one with its '
      'year', () {
    final now = DateTime(2026, 12, 27);
    expect(dayLabel(DateTime(2026, 3, 3), now, const Locale('ru')), '3 марта');
    expect(
      dayLabel(DateTime(2025, 3, 3), now, const Locale('ru')),
      startsWith('3 марта 2025'),
    );
    expect(dayLabel(DateTime(2026, 3, 3), now, const Locale('en')), 'March 3');
  });
}
