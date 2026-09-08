// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:io';
import 'dart:typed_data';

class ExifStripper {
  static const _jpegSoi = 0xFFD8;
  static const _app1Marker = 0xFFE1;
  static const _exifHeader = 0x45786966;

  static bool get enabled => true;

  static Future<Uint8List?> strip(Uint8List? data) async {
    if (data == null) return null;
    if (data.length < 4) return data;
    if (data[0] != 0xFF || data[1] != 0xD8) return data;

    final output = BytesBuilder();
    var i = 0;
    while (i + 1 < data.length) {
      final marker = (data[i] << 8) | data[i + 1];
      if (marker == _jpegSoi) {
        // SOI is a standalone 2-byte marker — copy both and stay aligned.
        output.add([data[i], data[i + 1]]);
        i += 2;
        continue;
      }
      if (marker < 0xFF01 || marker > 0xFFFE) break;
      if (marker == _app1Marker && i + 4 < data.length) {
        final segLen = ((data[i + 2] << 8) | data[i + 3]) + 2;
        if (segLen >= 8 && i + segLen <= data.length) {
          final exifIdent = ByteData.view(data.buffer, data.offsetInBytes + i + 4, 4);
          if (exifIdent.getUint32(0) == _exifHeader) {
            i += segLen;
            continue;
          }
        }
      }
      output.add([data[i]]);
      i++;
    }
    output.add(data.sublist(i));
    return output.toBytes();
  }

  static Future<void> stripFile(String path) async {
    final file = File(path);
    final original = await file.readAsBytes();
    final stripped = await strip(original);
    if (stripped != null && stripped.length < original.length) {
      await file.writeAsBytes(stripped);
    }
  }

  /// The EXIF Orientation tag (TIFF tag 0x0112) from a JPEG's APP1/Exif
  /// segment, per the standard 1-8 EXIF values (1 = normal). Returns 1 when
  /// the file isn't a JPEG, has no APP1/Exif segment, or the tag is
  /// otherwise absent/unparseable — i.e. "nothing to correct" is the safe
  /// default. Used by [ImageOrientation.bake] (features/image_orientation.dart)
  /// to decide whether a photo's pixels need rotating before it's sent
  /// (FC #1501) — deliberately kept in this pure-`dart:typed_data` file
  /// (no `dart:ui`) so it stays trivially unit-testable without a Flutter
  /// binding, mirroring [strip]'s own JPEG-marker-walking approach.
  static int readOrientation(Uint8List data) {
    if (data.length < 4 || data[0] != 0xFF || data[1] != 0xD8) return 1;
    var i = 2;
    while (i + 4 <= data.length) {
      if (data[i] != 0xFF) return 1;
      final marker = data[i + 1];
      // Standalone markers (no length field).
      if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) {
        i += 2;
        continue;
      }
      if (marker == 0xD9) return 1; // EOI — no APP1/Exif found
      if (marker == 0xDA) return 1; // SOS — entropy data follows; Exif only ever precedes it
      final segLen = (data[i + 2] << 8) | data[i + 3];
      if (segLen < 2 || i + 2 + segLen > data.length) return 1;
      if (marker == 0xE1 && segLen >= 8) {
        final s = i + 4;
        if (data[s] == 0x45 && data[s + 1] == 0x78 && data[s + 2] == 0x69 &&
            data[s + 3] == 0x66 && data[s + 4] == 0x00 && data[s + 5] == 0x00) {
          final orientation = _readTiffOrientation(data, s + 6);
          if (orientation != null) return orientation;
        }
      }
      i += 2 + segLen;
    }
    return 1;
  }

  /// Reads the Orientation tag (0x0112) out of IFD0 of a TIFF header
  /// starting at [tiffStart] (the byte right after the 'Exif\0\0' marker).
  /// Returns null when the TIFF header is malformed or has no such tag.
  static int? _readTiffOrientation(Uint8List data, int tiffStart) {
    if (tiffStart + 8 > data.length) return null;
    final bool little;
    if (data[tiffStart] == 0x49 && data[tiffStart + 1] == 0x49) {
      little = true;
    } else if (data[tiffStart] == 0x4D && data[tiffStart + 1] == 0x4D) {
      little = false;
    } else {
      return null;
    }
    final endian = little ? Endian.little : Endian.big;
    final bd = ByteData.sublistView(data);
    if (bd.getUint16(tiffStart + 2, endian) != 42) return null;
    final ifd0Offset = tiffStart + bd.getUint32(tiffStart + 4, endian);
    if (ifd0Offset < 0 || ifd0Offset + 2 > data.length) return null;
    final entryCount = bd.getUint16(ifd0Offset, endian);
    for (var e = 0; e < entryCount; e++) {
      final entryOffset = ifd0Offset + 2 + e * 12;
      if (entryOffset + 12 > data.length) break;
      if (bd.getUint16(entryOffset, endian) == 0x0112) {
        return bd.getUint16(entryOffset + 8, endian);
      }
    }
    return null;
  }
}
