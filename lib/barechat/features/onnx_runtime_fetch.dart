// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_ONNX_RUNTIME_FETCH
/// purpose: REQ-EMOJI-021 — keeps the ONNX Runtime native library
/// (libonnxruntime.so, 14-23 MB per ABI) out of the Android APK and fetches
/// it on first use of ML sticker background removal instead: downloads the
/// pinned onnxruntime-android AAR from Maven Central, checks the AAR's
/// sha256, extracts only `jni/<abi>/libonnxruntime.so`, checks that file's
/// per-ABI sha256, and stores it atomically in the app support directory.
/// intent: a file whose hash does not match a constant pinned in this source
/// is never handed to the dynamic linker (a native library runs with the
/// app's full privileges), so every failure path deletes what it wrote and
/// throws. The HTTP client and the target directory are injected so the whole
/// flow runs in tests without network. [OnnxRuntimeProvisioner] is the thin
/// Android glue: ensure the file, then ask the patched flutter_onnxruntime
/// plugin to `System.load` it before OrtEnvironment is first used.
/// END_ONNX_RUNTIME_FETCH
import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// ONNX Runtime version the pinned hashes below belong to. Must match
/// `onnxruntime-android` in third_party/flutter_onnxruntime/android/build.gradle
/// (the Java classes shipped in the APK talk to exactly this native build).
const String kOnnxRuntimeVersion = '1.23.0';

/// Maven Central location of the AAR that holds every ABI's libonnxruntime.so.
const String kOnnxRuntimeAarUrl =
    'https://repo1.maven.org/maven2/com/microsoft/onnxruntime/'
    'onnxruntime-android/$kOnnxRuntimeVersion/'
    'onnxruntime-android-$kOnnxRuntimeVersion.aar';

/// Size of the AAR in bytes: the real transfer size (the AAR carries all four
/// ABIs, so it is larger than the single libonnxruntime.so the app keeps) and
/// the progress total when the server sends no Content-Length.
const int kOnnxRuntimeAarBytes = 30037125;

/// sha256 of the AAR (its Maven-published .sha1 is
/// 964a60a42157880ab86123e443c747b035d096b3, cross-checked when pinning).
const String kOnnxRuntimeAarSha256 =
    '2b7e4ed3c3028a1b2afac8dc324442c70b8983fc1a7cb6adda4133030d53f20a';

/// sha256 of `jni/<abi>/libonnxruntime.so` inside that AAR, per Android ABI.
const Map<String, String> kOnnxRuntimeSoSha256 = {
  'arm64-v8a':
      'cd1285f8955f3abcb0127d1ffaf1e5da7893d2547872a831b4717c0bfe388328',
  'armeabi-v7a':
      '3b6ed91ef8792a0e11d79e58dff8a15e4e6825a75e6d618397d645343e1f9eb1',
  'x86_64': '63950eb2495baec6c561309c833f81ba5b6d90222491772941780c210c054fac',
  'x86': 'd6e5484c2f6dc9e0fc974f6e9f819a03fd4ae29a7e4f5ab914cf25b5f39b727f',
};

/// One progress report: [received] of [total] bytes of the AAR.
class OnnxFetchProgress {
  final int received;
  final int total;
  const OnnxFetchProgress(this.received, this.total);

  @override
  String toString() => 'OnnxFetchProgress($received/$total)';
}

/// Why the runtime could not be provided; [message] is for logs, the UI maps
/// the kind to a localized string.
class OnnxRuntimeFetchException implements Exception {
  final String message;
  const OnnxRuntimeFetchException(this.message);

  @override
  String toString() => 'OnnxRuntimeFetchException: $message';
}

/// The user cancelled the download.
class OnnxRuntimeFetchCancelled extends OnnxRuntimeFetchException {
  const OnnxRuntimeFetchCancelled() : super('download cancelled');
}

/// Lets the UI abort a running [OnnxRuntimeFetcher.ensure].
class OnnxFetchCancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

/// Android ABI directory name of the running process (the `jni/<abi>/` folder
/// inside the AAR), or null when this is not an Android process.
String? currentAndroidAbiName() {
  final abi = Abi.current();
  if (abi == Abi.androidArm64) return 'arm64-v8a';
  if (abi == Abi.androidArm) return 'armeabi-v7a';
  if (abi == Abi.androidX64) return 'x86_64';
  if (abi == Abi.androidIA32) return 'x86';
  return null;
}

/// purpose: Compare a file's sha256 with an expected hex digest.
/// input: path: String; expectedHex: String.
/// output: true only when the file exists and its digest equals expectedHex.
/// sideEffects: reads the file; runs in a helper isolate when [inIsolate].
Future<bool> fileMatchesSha256(
  String path,
  String expectedHex, {
  bool inIsolate = true,
}) {
  Future<bool> run() async {
    final f = File(path);
    if (!await f.exists()) return false;
    final digest = await sha256.bind(f.openRead()).first;
    return digest.toString() == expectedHex;
  }

  return inIsolate ? Isolate.run(run) : run();
}

// START_ONNX_RUNTIME_FETCHER
/// purpose: Download, verify and install libonnxruntime.so for one ABI.
/// intent: realizes: REQ-EMOJI-021. All hashes are constructor parameters
/// defaulting to the pinned production constants; tests inject their own with
/// a fake [http.Client] and a temp [rootDir].
// END_ONNX_RUNTIME_FETCHER
class OnnxRuntimeFetcher {
  final http.Client client;
  final Directory rootDir;
  final Uri aarUrl;
  final String aarSha256;
  final int aarBytes;
  final Map<String, String> soSha256ByAbi;

  OnnxRuntimeFetcher({
    required this.client,
    required this.rootDir,
    Uri? aarUrl,
    this.aarSha256 = kOnnxRuntimeAarSha256,
    this.aarBytes = kOnnxRuntimeAarBytes,
    this.soSha256ByAbi = kOnnxRuntimeSoSha256,
  }) : aarUrl = aarUrl ?? Uri.parse(kOnnxRuntimeAarUrl);

  /// purpose: Where the verified library for [abi] lives.
  /// input: abi: String — e.g. `arm64-v8a`. output: File (may not exist).
  /// sideEffects: none.
  File libraryFile(String abi) => File(
    '${rootDir.path}/onnxruntime-$kOnnxRuntimeVersion/$abi/libonnxruntime.so',
  );

  /// purpose: Return a verified libonnxruntime.so for [abi], downloading it
  /// when absent or when the stored file fails its hash check.
  /// input: abi: String; onProgress: AAR bytes received/total (monotonic, the
  /// last event has received == total); cancel: optional abort handle.
  /// output: the verified File. Throws [OnnxRuntimeFetchException] (never
  /// returns an unverified file) or [OnnxRuntimeFetchCancelled].
  /// sideEffects: network, writes under [rootDir]; on any failure removes the
  /// library and the temporary AAR it wrote. A valid file already present is
  /// re-hashed but causes no network call.
  Future<File> ensure(
    String abi, {
    void Function(OnnxFetchProgress)? onProgress,
    OnnxFetchCancelToken? cancel,
    bool hashInIsolate = true,
  }) async {
    final expectedSo = soSha256ByAbi[abi];
    if (expectedSo == null) {
      throw OnnxRuntimeFetchException('no pinned hash for ABI $abi');
    }
    final lib = libraryFile(abi);
    if (await fileMatchesSha256(
      lib.path,
      expectedSo,
      inIsolate: hashInIsolate,
    )) {
      return lib;
    }
    // Absent or corrupted: never keep a file that failed its check.
    await _deleteQuietly(lib);

    await lib.parent.create(recursive: true);
    final aar = File('${lib.parent.path}/onnxruntime.aar.part');
    final tmp = File('${lib.path}.tmp');
    try {
      await _download(aar, onProgress, cancel);
      if (!await fileMatchesSha256(
        aar.path,
        aarSha256,
        inIsolate: hashInIsolate,
      )) {
        throw const OnnxRuntimeFetchException('AAR sha256 mismatch');
      }
      final bytes = await _extract(aar.path, abi, hashInIsolate);
      if (sha256.convert(bytes).toString() != expectedSo) {
        throw const OnnxRuntimeFetchException(
          'libonnxruntime.so sha256 mismatch',
        );
      }
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(lib.path);
      return lib;
    } catch (_) {
      await _deleteQuietly(lib);
      rethrow;
    } finally {
      await _deleteQuietly(aar);
      await _deleteQuietly(tmp);
    }
  }

  Future<void> _download(
    File target,
    void Function(OnnxFetchProgress)? onProgress,
    OnnxFetchCancelToken? cancel,
  ) async {
    final http.StreamedResponse resp;
    try {
      resp = await client.send(http.Request('GET', aarUrl));
    } on OnnxRuntimeFetchException {
      rethrow;
    } catch (e) {
      throw OnnxRuntimeFetchException('download failed: $e');
    }
    if (resp.statusCode != 200) {
      throw OnnxRuntimeFetchException(
        'download failed: HTTP ${resp.statusCode}',
      );
    }
    final total = (resp.contentLength != null && resp.contentLength! > 0)
        ? resp.contentLength!
        : aarBytes;
    final sink = target.openWrite();
    var received = 0;
    try {
      await for (final chunk in resp.stream) {
        if (cancel?.isCancelled ?? false) {
          throw const OnnxRuntimeFetchCancelled();
        }
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(OnnxFetchProgress(received, total));
      }
      if (cancel?.isCancelled ?? false) {
        throw const OnnxRuntimeFetchCancelled();
      }
      await sink.flush();
    } on OnnxRuntimeFetchException {
      rethrow;
    } catch (e) {
      throw OnnxRuntimeFetchException('download failed: $e');
    } finally {
      await sink.close();
    }
    if (received != total) {
      // A truncated body would fail the hash anyway; fail early and clearly.
      throw OnnxRuntimeFetchException(
        'download incomplete: $received of $total bytes',
      );
    }
  }

  static Future<Uint8List> _extract(
    String aarPath,
    String abi,
    bool inIsolate,
  ) async {
    Uint8List? run() {
      final stream = InputFileStream(aarPath);
      try {
        final archive = ZipDecoder().decodeStream(stream);
        final entry = archive.findFile('jni/$abi/libonnxruntime.so');
        if (entry == null || !entry.isFile) return null;
        return Uint8List.fromList(entry.content as List<int>);
      } finally {
        stream.closeSync();
      }
    }

    final Uint8List? bytes;
    try {
      bytes = inIsolate ? await Isolate.run(run) : run();
    } catch (e) {
      throw OnnxRuntimeFetchException('AAR could not be read: $e');
    }
    if (bytes == null) {
      throw OnnxRuntimeFetchException('AAR has no jni/$abi/libonnxruntime.so');
    }
    return bytes;
  }

  static Future<void> _deleteQuietly(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}

// START_ONNX_RUNTIME_PROVISIONER
/// purpose: Android glue for [OnnxRuntimeFetcher]: make the ONNX Runtime
/// native library available to this process before ML background removal.
/// intent: realizes: REQ-EMOJI-021. One shared instance so the sticker
/// import UI can show download progress and a Cancel button while the
/// pipeline in sticker_background_removal.dart awaits [ensureLoaded]. A
/// failure (or cancel) is latched until [resetFailure], so one import does not
/// retry a broken download for every busy image; each such image then simply
/// keeps its original bytes.
// END_ONNX_RUNTIME_PROVISIONER
class OnnxRuntimeProvisioner {
  OnnxRuntimeProvisioner({
    Future<OnnxRuntimeFetcher> Function()? fetcherFactory,
    Future<void> Function(String path)? preload,
    String? Function()? abiName,
  }) : _fetcherFactory = fetcherFactory ?? _defaultFetcher,
       _preload = preload ?? _defaultPreload,
       _abiName = abiName ?? currentAndroidAbiName;

  /// The shared instance; assignable so tests can inject a fake fetcher.
  static OnnxRuntimeProvisioner instance = OnnxRuntimeProvisioner();

  final Future<OnnxRuntimeFetcher> Function() _fetcherFactory;
  final Future<void> Function(String path) _preload;
  final String? Function() _abiName;

  /// Download progress while a download runs, otherwise null.
  final ValueNotifier<OnnxFetchProgress?> progress = ValueNotifier(null);

  bool _loaded = false;
  Future<void>? _inFlight;
  OnnxFetchCancelToken? _token;
  Object? _failure;

  /// The error that made the runtime unavailable since the last
  /// [resetFailure], or null.
  Object? get failure => _failure;

  /// True when [failure] is a user cancel rather than a real error.
  bool get failureWasCancel => _failure is OnnxRuntimeFetchCancelled;

  /// purpose: Forget a latched failure so the next [ensureLoaded] tries again.
  /// sideEffects: clears state only.
  void resetFailure() => _failure = null;

  /// purpose: Abort a running download (no-op when none runs).
  /// sideEffects: flags the active cancel token.
  void cancel() => _token?.cancel();

  /// purpose: Ensure the runtime file exists, verified, and is loaded into
  /// the process. Idempotent once loaded.
  /// output: completes when `System.load` succeeded; throws the latched
  /// failure otherwise.
  /// sideEffects: may download ~30 MB (the AAR) and call the native preload.
  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    final failed = _failure;
    if (failed != null) return Future.error(failed);
    return _inFlight ??= _run().whenComplete(() => _inFlight = null);
  }

  Future<void> _run() async {
    final token = _token = OnnxFetchCancelToken();
    try {
      final abi = _abiName();
      if (abi == null) {
        throw const OnnxRuntimeFetchException('not an Android process');
      }
      final fetcher = await _fetcherFactory();
      final file = await fetcher.ensure(
        abi,
        cancel: token,
        onProgress: (p) => progress.value = p,
      );
      await _preload(file.path);
      _loaded = true;
    } catch (e) {
      _failure = e;
      rethrow;
    } finally {
      progress.value = null;
      _token = null;
    }
  }

  static Future<OnnxRuntimeFetcher> _defaultFetcher() async =>
      OnnxRuntimeFetcher(
        client: http.Client(),
        rootDir: await getApplicationSupportDirectory(),
      );

  static Future<void> _defaultPreload(String path) => const MethodChannel(
    'flutter_onnxruntime',
  ).invokeMethod<void>('preloadNativeRuntime', {'path': path});
}
