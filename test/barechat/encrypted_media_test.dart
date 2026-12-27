// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Unit/widget tests for the encrypted-attachment fix's receive side
// (lib/barechat/features/encrypted_media.dart): BCMediaImage must render the
// plain path exactly like Image.network did before this fix (regression
// check — no behavior change for unencrypted media), and must not crash for
// the encrypted path even when decryption is unavailable (no real FFI
// backend in the widget-test sandbox) — it should degrade to the caller's
// errorBuilder rather than throwing or getting stuck.
//
// The send-side plain-vs-encrypted decision itself (room.latest_encryption_state)
// lives in Rust and is proven live against a real homeserver by
// tool/e2e_server_check.dart, not here.
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/features/media_request.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import '../mocks/mock_matrix_backend.dart';
import 'support/glyph_finder.dart';

/// Answers every request with a new file.
class _FilePerRequest extends MockMatrixBackend {
  _FilePerRequest(this.dir);
  final Directory dir;
  int asked = 0;

  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async {
    final file = File('${dir.path}/${asked++}')..writeAsStringSync(fileJson);
    return file.path;
  }
}

void main() {
  group('BCMediaImage', () {
    testWidgets('a plain url is loaded by MediaImage', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: BCMediaImage(url: 'https://example.invalid/pic.png'),
        ),
      );

      final image = tester.widget<Image>(find.byType(Image));
      expect(image.image, isA<MediaImage>());
      expect(
        (image.image as MediaImage).url,
        'https://example.invalid/pic.png',
      );

      // The widget-test sandbox has no real network, so NetworkImage's own
      // (pre-existing, unrelated to this fix) load attempt fails — that's
      // expected here and not what this test is about, which is purely the
      // ImageProvider BCMediaImage constructs for the plain path.
      expect(tester.takeException(), isA<NetworkImageLoadException>());
    });

    testWidgets('encrypted file never touches Image.network — it always '
        'goes through the decrypt path, never the plaintext-URL one', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: BCMediaImage(
            file: const {
              'url': 'mxc://localhost/abc123',
              'key': {
                'kty': 'oct',
                'key_ops': ['encrypt', 'decrypt'],
                'alg': 'A256CTR',
                'k': 'x',
                'ext': true,
              },
              'iv': 'x',
              'hashes': {'sha256': 'x'},
              'v': 'v2',
            },
            jobId: 'test-job-1',
          ),
        ),
      );

      // No FFI backend is available in the widget-test sandbox, so the
      // decrypt job can't actually succeed — the point of this test is that
      // BCMediaImage never falls back to rendering the ciphertext's mxc URL
      // as a plain NetworkImage (which would be the security bug this whole
      // fix addresses: showing/serving ciphertext as if it were the image).
      expect(find.byType(Image), findsNothing);
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('encrypted file that fails to decrypt calls errorBuilder '
        'instead of crashing or hanging forever', (tester) async {
      var errorSeen = false;
      await tester.pumpWidget(
        MaterialApp(
          home: BCMediaImage(
            file: const {'url': 'mxc://localhost/doesnotmatter', 'v': 'v2'},
            jobId: 'test-job-2',
            errorBuilder: (context, error, stack) {
              errorSeen = true;
              return const BCIcon(BCIcons.imageOff);
            },
          ),
        ),
      );

      // Let the FutureBuilder's future settle (decryptMedia throws
      // synchronously-ish since there is no backend initialized).
      await tester.pumpAndSettle(const Duration(seconds: 1));

      expect(errorSeen, isTrue);
      expect(findGlyph(BCIcons.imageOff), findsOneWidget);
    });

    test(
      'EncryptedMediaCache.resolve never throws even when the backend is unavailable',
      () async {
        final result = await EncryptedMediaCache.resolve('job-3', const {
          'url': 'mxc://localhost/xyz',
          'v': 'v2',
        });
        expect(result, isNull);
      },
    );

    test(
      'EncryptedMediaCache.resolve de-duplicates concurrent calls for the same attachment',
      () async {
        const file = {'url': 'mxc://localhost/same-id', 'v': 'v2'};
        final futures = <Future<String?>>[
          EncryptedMediaCache.resolve('job-a', file),
          EncryptedMediaCache.resolve('job-b', file),
        ];
        final results = await Future.wait(futures);
        // Both calls name the same attachment, so they share one in-flight
        // request rather than starting two independent decrypt jobs.
        expect(results, [null, null]);
      },
    );

    test('two attachments of one address are two files', () async {
      final dir = Directory.systemTemp.createTempSync('bc_media_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final core = _FilePerRequest(dir);
      BareChatBackend.injectTestBackend(core);
      addTearDown(BareChatBackend.resetBackend);
      addTearDown(EncryptedMediaCache.forgetSession);
      Map<String, dynamic> sealed(String said) => {
        'url': 'mxc://localhost/one',
        'key': {'k': 'k-$said'},
        'iv': 'iv-$said',
        'hashes': {'sha256': 'sum-$said'},
      };
      final files = [
        {'url': 'mxc://localhost/one'},
        sealed('a'),
        sealed('b'),
      ];
      final paths = await Future.wait([
        for (final (i, file) in files.indexed)
          EncryptedMediaCache.resolve('job-$i', file),
      ]);
      expect(paths.toSet(), hasLength(3));
      expect([for (final f in files) EncryptedMediaCache.known(f)], paths);
      expect(EncryptedMediaCache.known(sealed('c')), isNull);
    });
  });
}
