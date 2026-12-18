// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('report refusal is a human message, not a raw backend exception', () {
    const failure = ReportFailed();
    expect(failure.toString(), isNot(contains('Exception:')));
    expect(failure.toString(), isNot(contains('Report failed')));
    expect(L10nEn().chatViewReportFailed,
        'Could not submit the report. Please try again.');
  });
}
