// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// ext.barechat.seek: an absolute position seeks even while the player
// reports no duration yet; a fraction still needs the duration.
import 'dart:convert';

import 'package:barechat/barechat/features/dev_media_seek.dart';
import 'package:barechat/barechat/features/dev_vmservice.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Duration? pos;
  setUp(() {
    pos = const Duration(seconds: 1);
    DevMediaSeek.audioSeek = (t) async => pos = t;
    DevMediaSeek.audioPosition = () => pos;
    DevMediaSeek.audioDuration = () => null; // platform has not reported it yet
  });
  tearDown(() {
    DevMediaSeek.audioSeek = null;
    DevMediaSeek.audioPosition = null;
    DevMediaSeek.audioDuration = null;
  });

  testWidgets('positionMs seeks while the duration is unknown', (tester) async {
    final fut = DevVmService.seekExtension(
      'ext.barechat.seek',
      {'kind': 'audio', 'positionMs': '1500'},
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final r = await fut;
    expect(r.errorCode, isNull, reason: '${r.errorDetail}');
    final j = jsonDecode(r.result!) as Map<String, dynamic>;
    expect(j['seeked'], true);
    expect(j['positionAfterMs'], 1500);
    expect(j['durationMs'], isNull);
  });

  testWidgets('fraction still reports not ready without a duration',
      (tester) async {
    final r = await DevVmService.seekExtension(
      'ext.barechat.seek',
      {'kind': 'audio', 'fraction': '0.5'},
    );
    expect(r.errorCode, isNotNull);
    expect(r.errorDetail, contains('not ready'));
    expect(pos, const Duration(seconds: 1), reason: 'no seek happened');
  });
}
