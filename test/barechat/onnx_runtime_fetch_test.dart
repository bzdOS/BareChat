// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_ONNX_RUNTIME_FETCH_TEST
/// purpose: REQ-EMOJI-021 — behaviour tests for the first-use download of the
/// ONNX Runtime native library: verified install, hash-mismatch refusal,
/// no-network reuse, corruption repair and progress reporting. A fake HTTP
/// client serves a small fake AAR; the hashes under test are injected.
// END_ONNX_RUNTIME_FETCH_TEST
import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:barechat/barechat/features/onnx_runtime_fetch.dart';
import 'package:barechat/barechat/features/sticker_background_removal.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

class _FakeAar {
  final Uint8List aar;
  final Uint8List so;
  final String aarSha;
  final String soSha;
  _FakeAar(this.aar, this.so)
    : aarSha = sha256.convert(aar).toString(),
      soSha = sha256.convert(so).toString();

  factory _FakeAar.build({String soContent = 'fake-libonnxruntime-arm64'}) {
    final so = Uint8List.fromList(List.generate(5000, (i) => (i * 7) & 0xff))
      ..setAll(0, soContent.codeUnits);
    final archive = Archive()
      ..addFile(ArchiveFile('jni/arm64-v8a/libonnxruntime.so', so.length, so))
      ..addFile(ArchiveFile('jni/x86_64/libonnxruntime.so', 3, [1, 2, 3]));
    return _FakeAar(Uint8List.fromList(ZipEncoder().encode(archive)), so);
  }
}

class _FakeClient extends http.BaseClient {
  final Uint8List body;
  int sends = 0;
  _FakeClient(this.body);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sends++;
    final chunks = <List<int>>[];
    for (var i = 0; i < body.length; i += 64) {
      chunks.add(body.sublist(i, (i + 64).clamp(0, body.length)));
    }
    return http.StreamedResponse(
      Stream.fromIterable(chunks),
      200,
      contentLength: body.length,
    );
  }
}

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('onnx_fetch_test'));
  tearDown(() => root.deleteSync(recursive: true));

  OnnxRuntimeFetcher fetcher(
    _FakeClient c, {
    required String aarSha,
    required String soSha,
  }) => OnnxRuntimeFetcher(
    client: c,
    rootDir: root,
    aarSha256: aarSha,
    aarBytes: c.body.length,
    soSha256ByAbi: {'arm64-v8a': soSha},
  );

  List<String> leftovers() => root
      .listSync(recursive: true)
      .whereType<File>()
      .map((f) => f.path)
      .toList();

  test('pinned production hashes are well-formed sha256 for all four ABIs', () {
    final hex = RegExp(r'^[0-9a-f]{64}$');
    expect(hex.hasMatch(kOnnxRuntimeAarSha256), isTrue);
    expect(kOnnxRuntimeSoSha256.keys.toSet(), {
      'arm64-v8a',
      'armeabi-v7a',
      'x86_64',
      'x86',
    });
    for (final h in kOnnxRuntimeSoSha256.values) {
      expect(hex.hasMatch(h), isTrue);
    }
  });

  test(
    '(a) happy path installs the verified library and removes the AAR',
    () async {
      final fake = _FakeAar.build();
      final client = _FakeClient(fake.aar);
      final f = fetcher(client, aarSha: fake.aarSha, soSha: fake.soSha);
      final file = await f.ensure('arm64-v8a', hashInIsolate: false);
      expect(await file.readAsBytes(), fake.so);
      expect(client.sends, 1);
      expect(leftovers(), [file.path]);
    },
  );

  test('(b) AAR hash mismatch leaves no file and throws', () async {
    final fake = _FakeAar.build();
    final client = _FakeClient(fake.aar);
    final f = fetcher(client, aarSha: '0' * 64, soSha: fake.soSha);
    await expectLater(
      f.ensure('arm64-v8a', hashInIsolate: false),
      throwsA(isA<OnnxRuntimeFetchException>()),
    );
    expect(leftovers(), isEmpty);
    expect(f.libraryFile('arm64-v8a').existsSync(), isFalse);
  });

  test('(c) library hash mismatch leaves no file and throws', () async {
    final fake = _FakeAar.build();
    final client = _FakeClient(fake.aar);
    final f = fetcher(client, aarSha: fake.aarSha, soSha: '1' * 64);
    await expectLater(
      f.ensure('arm64-v8a', hashInIsolate: false),
      throwsA(isA<OnnxRuntimeFetchException>()),
    );
    expect(leftovers(), isEmpty);
  });

  test('(d) a valid file already present causes no network call', () async {
    final fake = _FakeAar.build();
    final client = _FakeClient(fake.aar);
    final f = fetcher(client, aarSha: fake.aarSha, soSha: fake.soSha);
    await f.ensure('arm64-v8a', hashInIsolate: false);
    expect(client.sends, 1);
    final again = await f.ensure('arm64-v8a', hashInIsolate: false);
    expect(client.sends, 1);
    expect(await again.readAsBytes(), fake.so);
  });

  test('(e) a corrupted stored file is re-downloaded', () async {
    final fake = _FakeAar.build();
    final client = _FakeClient(fake.aar);
    final f = fetcher(client, aarSha: fake.aarSha, soSha: fake.soSha);
    final file = await f.ensure('arm64-v8a', hashInIsolate: false);
    await file.writeAsBytes([9, 9, 9]);
    final repaired = await f.ensure('arm64-v8a', hashInIsolate: false);
    expect(client.sends, 2);
    expect(await repaired.readAsBytes(), fake.so);
  });

  test('(f) progress is monotonic and ends at total', () async {
    final fake = _FakeAar.build();
    final client = _FakeClient(fake.aar);
    final f = fetcher(client, aarSha: fake.aarSha, soSha: fake.soSha);
    final events = <OnnxFetchProgress>[];
    await f.ensure('arm64-v8a', onProgress: events.add, hashInIsolate: false);
    expect(events.length, greaterThan(1));
    for (var i = 1; i < events.length; i++) {
      expect(events[i].received, greaterThan(events[i - 1].received));
    }
    expect(events.last.received, events.last.total);
    expect(events.last.total, fake.aar.length);
  });

  test('cancel aborts the download and leaves no file', () async {
    final fake = _FakeAar.build();
    final client = _FakeClient(fake.aar);
    final f = fetcher(client, aarSha: fake.aarSha, soSha: fake.soSha);
    final token = OnnxFetchCancelToken();
    await expectLater(
      f.ensure(
        'arm64-v8a',
        cancel: token,
        onProgress: (_) => token.cancel(),
        hashInIsolate: false,
      ),
      throwsA(isA<OnnxRuntimeFetchCancelled>()),
    );
    expect(leftovers(), isEmpty);
  });

  test('the real isolate hashing path works too', () async {
    final fake = _FakeAar.build();
    final client = _FakeClient(fake.aar);
    final f = fetcher(client, aarSha: fake.aarSha, soSha: fake.soSha);
    final file = await f.ensure('arm64-v8a');
    expect(await file.readAsBytes(), fake.so);
    expect(await fileMatchesSha256(file.path, fake.soSha), isTrue);
  });

  group('OnnxRuntimeProvisioner', () {
    test('downloads, preloads once, and is idempotent', () async {
      final fake = _FakeAar.build();
      final client = _FakeClient(fake.aar);
      final preloaded = <String>[];
      final p = OnnxRuntimeProvisioner(
        fetcherFactory: () async =>
            fetcher(client, aarSha: fake.aarSha, soSha: fake.soSha),
        preload: (path) async => preloaded.add(path),
        abiName: () => 'arm64-v8a',
      );
      await p.ensureLoaded();
      await p.ensureLoaded();
      expect(preloaded.length, 1);
      expect(preloaded.single.endsWith('libonnxruntime.so'), isTrue);
      expect(p.progress.value, isNull);
    });

    test('a failure is latched until reset and nothing is preloaded', () async {
      final fake = _FakeAar.build();
      final client = _FakeClient(fake.aar);
      var preloads = 0;
      final p = OnnxRuntimeProvisioner(
        fetcherFactory: () async =>
            fetcher(client, aarSha: '0' * 64, soSha: fake.soSha),
        preload: (path) async => preloads++,
        abiName: () => 'arm64-v8a',
      );
      await expectLater(
        p.ensureLoaded(),
        throwsA(isA<OnnxRuntimeFetchException>()),
      );
      await expectLater(
        p.ensureLoaded(),
        throwsA(isA<OnnxRuntimeFetchException>()),
      );
      expect(client.sends, 1);
      expect(preloads, 0);
      expect(p.failure, isNotNull);
      p.resetFailure();
      expect(p.failure, isNull);
    });
  });

  group('ML removal asks for the runtime first', () {
    final original = OnnxRuntimeProvisioner.instance;
    tearDown(() {
      OnnxRuntimeProvisioner.instance = original;
      debugDefaultTargetPlatformOverride = null;
    });

    test(
      'on Android a failed fetch stops the plugin call and the pipeline keeps the bytes',
      () async {
        var fetchAttempts = 0;
        OnnxRuntimeProvisioner.instance = OnnxRuntimeProvisioner(
          fetcherFactory: () async {
            fetchAttempts++;
            throw const OnnxRuntimeFetchException('offline');
          },
          abiName: () => 'arm64-v8a',
        );
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final input = Uint8List.fromList([1, 2, 3, 4, 5]);
        await expectLater(
          defaultBusyBackgroundRemover(input),
          throwsA(isA<OnnxRuntimeFetchException>()),
        );
        expect(fetchAttempts, 1);
      },
    );

    test('on Linux the runtime fetch is not consulted', () async {
      var fetchAttempts = 0;
      OnnxRuntimeProvisioner.instance = OnnxRuntimeProvisioner(
        fetcherFactory: () async {
          fetchAttempts++;
          throw const OnnxRuntimeFetchException('must not be called');
        },
      );
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      // The plugin itself is absent in the test harness and throws; only the
      // fetch counter matters here.
      await defaultBusyBackgroundRemover(
        Uint8List.fromList([1]),
      ).then((_) {}, onError: (_) {});
      expect(fetchAttempts, 0);
    });
  });
}
