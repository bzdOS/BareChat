// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A link to a room whose id contains `#` loses the rest of the id before the
// app ever reads it.
//
// `#` starts a fragment, so a link written the natural way — matrix.to/#/ followed
// by the id — is parsed as "path up to the first #, fragment after it". The id
// is not truncated by our reading of the link; it has already been cut by
// parsing it, and everything after the `#` is sitting in the fragment where an
// id is not looked for. That is the same shape as the timeline defect: a room
// called `!` and nothing that says why.
//
// This asserts the id survives, in both forms a link can arrive in. Both were
// red before the reader decoded the id: a hand-written link and an encoded one
// handed on the three characters %23 as part of the room's name.
import 'package:barechat/barechat/features/deep_links.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a room id with a hash survives a matrix.to link', () {
    const roomWithHash = '!a#b:c';
    final target = targetFromUri(
      Uri.parse('https://matrix.to/#/$roomWithHash'),
    );

    // ignore: avoid_print
    print('DEEPLINK raw=#/$roomWithHash -> roomId=${target?.roomId}');

    expect(
      target?.roomId,
      roomWithHash,
      reason:
          'the id must arrive whole: everything after the first # is '
          'truncated away before the app reads the link',
    );
  });

  test('a percent-encoded id is decoded, not carried as text', () {
    final target = targetFromUri(Uri.parse('https://matrix.to/#/!a%23b:c'));

    // ignore: avoid_print
    print('DEEPLINK encoded=#/!a%23b:c -> roomId=${target?.roomId}');

    expect(
      target?.roomId,
      '!a#b:c',
      reason:
          'the link carries the id encoded, and what the app needs is '
          'the id — sending "%23" on to the server asks about a room whose '
          'name literally contains those three characters',
    );
  });
}
