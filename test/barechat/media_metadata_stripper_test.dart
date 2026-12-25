// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MEDIA-061: "Remove metadata" must cover PNG and MP4/MOV, not only
// JPEG, by rewriting the container with the media payload untouched.
import 'dart:io';
import 'dart:typed_data';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/features/linux_file_picker.dart';
import 'package:barechat/barechat/features/outgoing_media.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'b3_chat_view_harness.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';
import 'support/finders.g.dart';

int _crcTable(int n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
}

int _crc(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c = _crcTable((c ^ b) & 0xFF) ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

List<int> _be32(int v) => [
  (v >> 24) & 255,
  (v >> 16) & 255,
  (v >> 8) & 255,
  v & 255,
];

List<int> _pngChunk(String type, List<int> data) {
  final body = [...type.codeUnits, ...data];
  return [..._be32(data.length), ...body, ..._be32(_crc(body))];
}

/// Splits a PNG into (type, whole chunk bytes).
List<MapEntry<String, List<int>>> _chunks(Uint8List d) {
  final out = <MapEntry<String, List<int>>>[];
  var i = 8;
  while (i < d.length) {
    final len = (d[i] << 24) | (d[i + 1] << 16) | (d[i + 2] << 8) | d[i + 3];
    out.add(
      MapEntry(
        String.fromCharCodes(d.sublist(i + 4, i + 8)),
        d.sublist(i, i + 12 + len),
      ),
    );
    i += 12 + len;
  }
  return out;
}

Uint8List _pngWithMetadata() {
  final image = img.Image(width: 8, height: 8);
  for (var y = 0; y < 8; y++) {
    for (var x = 0; x < 8; x++) {
      image.setPixelRgb(x, y, x * 30, y * 30, 99);
    }
  }
  final plain = img.encodePng(image);
  final c = _chunks(plain);
  final out = BytesBuilder()..add(plain.sublist(0, 8));
  for (final e in c) {
    if (e.key == 'IDAT') {
      out.add(_pngChunk('tEXt', 'GPS\x0051.5N 0.1W'.codeUnits));
      out.add(_pngChunk('eXIf', [0x4D, 0x4D, 0, 42, 0, 0, 0, 8, 0, 0]));
    }
    out.add(e.value);
  }
  return out.toBytes();
}

List<int> _atom(String type, List<int> payload) => [
  ..._be32(payload.length + 8),
  ...type.codeUnits,
  ...payload,
];

/// ftyp, moov(mvhd, trak(stbl(stco)), udta(©xyz)), mdat. One chunk at
/// the very start of mdat, so the stco value must move when udta is removed.
Uint8List _mp4WithLocation({bool moovFirst = true}) {
  final ftyp = _atom('ftyp', [
    ...'isom'.codeUnits,
    0,
    0,
    2,
    0,
    ...'isom'.codeUnits,
  ]);
  final mdatPayload = List<int>.generate(40, (i) => 200 - i);
  final mdat = _atom('mdat', mdatPayload);
  List<int> build(int chunkOffset) {
    final stco = _atom('stco', [
      0,
      0,
      0,
      0,
      ..._be32(1),
      ..._be32(chunkOffset),
    ]);
    final trak = _atom(
      'trak',
      _atom('mdia', _atom('minf', _atom('stbl', stco))),
    );
    final xyz = _atom('©xyz', [0, 18, 0, 0, ...'+51.5000-000.1000/'.codeUnits]);
    final udta = _atom('udta', xyz);
    return _atom('moov', [
      ..._atom('mvhd', List.filled(100, 0)),
      ...trak,
      ...udta,
    ]);
  }

  if (moovFirst) {
    final moovLen = build(0).length;
    final off = ftyp.length + moovLen + 8; // first mdat payload byte
    return Uint8List.fromList([...ftyp, ...build(off), ...mdat]);
  }
  final off = ftyp.length + 8;
  return Uint8List.fromList([...ftyp, ...mdat, ...build(off)]);
}

List<int> _find(Uint8List d, String type) {
  final pat = type.codeUnits;
  for (var i = 0; i + 4 <= d.length; i++) {
    var m = true;
    for (var k = 0; k < 4; k++) {
      if (d[i + k] != pat[k]) {
        m = false;
        break;
      }
    }
    if (m) return [i];
  }
  return [];
}

/// Walks moov and returns the stco entry (independent of the code under test).
int _stcoEntry(Uint8List d) {
  final at = _find(d, 'stco').single;
  final p = at + 4 + 4 + 4; // type, version/flags, count
  return (d[p] << 24) | (d[p + 1] << 16) | (d[p + 2] << 8) | d[p + 3];
}

/// All top-level atoms must tile the file exactly.
void _expectTiles(Uint8List d) {
  var i = 0;
  while (i < d.length) {
    final s = (d[i] << 24) | (d[i + 1] << 16) | (d[i + 2] << 8) | d[i + 3];
    expect(s, greaterThanOrEqualTo(8));
    i += s;
  }
  expect(i, d.length);
}

void main() {
  test('PNG: tEXt and eXIf are removed, IDAT and CRCs are identical', () async {
    final original = _pngWithMetadata();
    expect(_chunks(original).map((e) => e.key), containsAll(['tEXt', 'eXIf']));
    final sent = await prepareOutgoingBytes(
      original,
      'image/png',
      removeMetadata: true,
    );
    final types = _chunks(sent).map((e) => e.key).toList();
    expect(types, isNot(contains('tEXt')));
    expect(types, isNot(contains('eXIf')));
    expect(types.first, 'IHDR');
    expect(types.last, 'IEND');
    List<int> idat(Uint8List d) => _chunks(
      d,
    ).where((e) => e.key == 'IDAT').expand((e) => e.value).toList();
    expect(idat(sent), orderedEquals(idat(original)));
    expect(img.decodePng(sent), isNotNull);
  });

  test('PNG: toggle off sends the original bytes', () async {
    final original = _pngWithMetadata();
    final sent = await prepareOutgoingBytes(
      original,
      'image/png',
      removeMetadata: false,
    );
    expect(sent, orderedEquals(original));
  });

  test('PNG declared as image/jpeg is still detected and stripped', () async {
    final sent = await prepareOutgoingBytes(
      _pngWithMetadata(),
      'image/jpeg',
      removeMetadata: true,
    );
    expect(_chunks(sent).map((e) => e.key), isNot(contains('eXIf')));
  });

  test('truncated PNG is passed through, not half-rewritten', () async {
    final bad = Uint8List.sublistView(_pngWithMetadata(), 0, 40);
    final sent = await prepareOutgoingBytes(
      bad,
      'image/png',
      removeMetadata: true,
    );
    expect(sent, orderedEquals(bad));
  });

  for (final moovFirst in [true, false]) {
    test(
      'MP4 (moov ${moovFirst ? "before" : "after"} mdat): udta/(c)xyz removed, '
      'parses, stco still points at the same mdat byte',
      () async {
        final original = _mp4WithLocation(moovFirst: moovFirst);
        expect(_find(original, '©xyz'), isNotEmpty);
        final sent = await prepareOutgoingBytes(
          original,
          'video/mp4',
          removeMetadata: true,
        );
        expect(_find(sent, '©xyz'), isEmpty);
        expect(_find(sent, 'udta'), isEmpty);
        expect(sent.length, lessThan(original.length));
        _expectTiles(sent);
        // The chunk offset must still address the first mdat payload byte (200).
        expect(sent[_stcoEntry(sent)], 200);
        expect(original[_stcoEntry(original)], 200);
        // mdat payload identical.
        final mo = _find(original, 'mdat').single;
        final ms = _find(sent, 'mdat').single;
        expect(
          sent.sublist(ms + 4, ms + 44),
          orderedEquals(original.sublist(mo + 4, mo + 44)),
        );
      },
    );
  }

  test('MP4: toggle off sends original bytes', () async {
    final original = _mp4WithLocation();
    final sent = await prepareOutgoingBytes(
      original,
      'video/mp4',
      removeMetadata: false,
    );
    expect(sent, orderedEquals(original));
  });

  test('fragmented MP4 (moof) is passed through untouched', () async {
    final o = _mp4WithLocation();
    final frag = Uint8List.fromList([
      ...o,
      ..._atom('moof', List.filled(8, 0)),
    ]);
    final sent = await prepareOutgoingBytes(
      frag,
      'video/mp4',
      removeMetadata: true,
    );
    expect(sent, orderedEquals(frag));
  });

  // Real-file proof: a file made by ffmpeg, checked by ffprobe/ffmpeg.
  final hasFfmpeg =
      Process.runSync('which', ['ffmpeg']).exitCode == 0 &&
      Process.runSync('which', ['ffprobe']).exitCode == 0;
  for (final faststart in [false, true]) {
    test(
      'real ffmpeg MP4 (faststart=$faststart): location gone, still decodes',
      () async {
        final dir = Directory.systemTemp.createTempSync('mp4strip');
        addTearDown(() => dir.deleteSync(recursive: true));
        final src = '${dir.path}/src.mp4';
        final r = Process.runSync('ffmpeg', [
          '-v',
          'error',
          '-f',
          'lavfi',
          '-i',
          'testsrc=d=1:s=64x64:r=10',
          '-metadata',
          'location=+12.3456+065.4321/',
          '-c:v',
          'libx264',
          '-t',
          '1',
          if (faststart) ...['-movflags', '+faststart'],
          src,
        ]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
        final original = File(src).readAsBytesSync();
        String fmt(String p) =>
            Process.runSync('ffprobe', [
                  '-v',
                  'error',
                  '-show_format',
                  p,
                ]).stdout
                as String;
        expect(fmt(src), contains('065.4321'));
        final sent = await prepareOutgoingBytes(
          original,
          'video/mp4',
          removeMetadata: true,
        );
        final out = '${dir.path}/out.mp4';
        File(out).writeAsBytesSync(sent);
        expect(sent.length, lessThan(original.length));
        final streams = Process.runSync('ffprobe', [
          '-v',
          'error',
          '-show_streams',
          out,
        ]);
        expect(streams.exitCode, 0);
        expect(streams.stdout, contains('codec_name=h264'));
        final dec = Process.runSync('ffmpeg', [
          '-v',
          'error',
          '-i',
          out,
          '-f',
          'null',
          '-',
        ]);
        expect(dec.exitCode, 0);
        expect((dec.stderr as String).trim(), isEmpty);
        expect(fmt(out), isNot(contains('065.4321')));
        expect(fmt(out), isNot(contains('location')));
      },
      skip: hasFfmpeg ? false : 'ffmpeg/ffprobe not installed',
    );
  }

  // The chat view's send path: a PNG staged through the file picker goes out
  // through prepareOutgoingBytes with the "Remove metadata" toggle's value.
  group('chat view send path', () {
    setUpAll(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      await BareChatBackend().init();
      await initializeDateFormatting();
    });
    tearDown(() => LinuxFilePickerWithParent.debugPickerOverride = null);

    Future<B3ChatBackend> stagePng(WidgetTester tester, Uint8List png) async {
      final picker = _FakeFilePicker(
        FilePickerResult([
          PlatformFile(name: 'photo.png', size: png.length, bytes: png),
        ]),
      );
      FilePicker.platform = picker;
      LinuxFilePickerWithParent.debugPickerOverride = picker;
      final backend = B3ChatBackend();
      await pumpB3ChatView(tester, backend);
      await tester.tap(find.byKey(ChatKeys.chatComposerAttachFile));
      await tester.pump(const Duration(milliseconds: 300));
      tester
          .widget<ListTile>(find.ancestor(
              of: find.text('Files'), matching: find.byType(ListTile)))
          .onTap!();
      await tester.pump(const Duration(milliseconds: 300));
      tester
          .widget<TextButton>(find
              .ancestor(
                  of: find.text('Browse files…'),
                  matching: find.byType(TextButton))
              .first)
          .onPressed!();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(BCPendingFilesBar), findsOneWidget);
      return backend;
    }

    Future<void> send(WidgetTester tester) async {
      await tester.tap(ChatFinders.chatSendButtonByKey);
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    testWidgets('toggle on: the backend receives the stripped bytes',
        (tester) async {
      final png = _pngWithMetadata();
      final backend = await stagePng(tester, png);
      await tester.tap(find.byKey(ChatKeys.removeMetadataToggle));
      await tester.pump();
      await send(tester);

      expect(backend.sentMedia, hasLength(1));
      final expected = await prepareOutgoingBytes(
        png,
        'image/png',
        removeMetadata: true,
      );
      expect(expected.length, lessThan(png.length));
      expect(backend.sentMedia.single.data, orderedEquals(expected));
    });

    testWidgets('toggle off: the backend receives the original bytes',
        (tester) async {
      final png = _pngWithMetadata();
      final backend = await stagePng(tester, png);
      await send(tester);

      expect(backend.sentMedia, hasLength(1));
      expect(backend.sentMedia.single.data, orderedEquals(png));
    });
  });
}

class _FakeFilePicker extends FilePicker {
  _FakeFilePicker(this.result);
  final FilePickerResult? result;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => result;
}
