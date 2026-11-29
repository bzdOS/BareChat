// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:typed_data';

/// REQ-MEDIA-061: lossless metadata removal for PNG and MP4/MOV, done by
/// rewriting the container structure. Neither function re-encodes anything:
/// PNG image data chunks and MP4 media data (mdat) are copied byte for byte.
/// Both return null when the input is not that format or is malformed, so the
/// caller keeps the original bytes instead of shipping a half-rewritten file.
class MediaMetadataStripper {
  static const _pngSig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

  /// Ancillary PNG chunks that carry textual or EXIF/time metadata.
  static const _pngMetaChunks = {'tEXt', 'zTXt', 'iTXt', 'eXIf', 'tIME'};

  static bool isPng(Uint8List d) {
    if (d.length < 8) return false;
    for (var i = 0; i < 8; i++) {
      if (d[i] != _pngSig[i]) return false;
    }
    return true;
  }

  static bool isMp4(Uint8List d) =>
      d.length >= 12 &&
      d[4] == 0x66 &&
      d[5] == 0x74 &&
      d[6] == 0x79 &&
      d[7] == 0x70; // ftyp

  static String _type(Uint8List d, int o) =>
      String.fromCharCodes(d.sublist(o, o + 4));

  static int _u32(Uint8List d, int o) =>
      ((d[o] << 24) | (d[o + 1] << 16) | (d[o + 2] << 8) | d[o + 3]) &
      0xFFFFFFFF;

  static int _u64(Uint8List d, int o) => (_u32(d, o) << 32) | _u32(d, o + 4);

  static void _w32(Uint8List d, int o, int v) {
    d[o] = (v >> 24) & 0xFF;
    d[o + 1] = (v >> 16) & 0xFF;
    d[o + 2] = (v >> 8) & 0xFF;
    d[o + 3] = v & 0xFF;
  }

  static void _w64(Uint8List d, int o, int v) {
    _w32(d, o, (v >> 32) & 0xFFFFFFFF);
    _w32(d, o + 4, v & 0xFFFFFFFF);
  }

  /// Drops tEXt/zTXt/iTXt/eXIf/tIME chunks; every other chunk (including its
  /// CRC and all IDAT data) is copied unchanged.
  static Uint8List? stripPng(Uint8List d) {
    if (!isPng(d)) return null;
    final out = BytesBuilder(copy: false)..add(d.sublist(0, 8));
    var i = 8;
    var sawEnd = false;
    while (i < d.length) {
      if (i + 12 > d.length) return null;
      final len = _u32(d, i);
      final end = i + 12 + len;
      if (end > d.length) return null;
      final type = _type(d, i + 4);
      if (!_pngMetaChunks.contains(type)) out.add(d.sublist(i, end));
      i = end;
      if (type == 'IEND') {
        sawEnd = true;
        break;
      }
    }
    if (!sawEnd) return null;
    return out.toBytes();
  }

  // ---- MP4 / MOV ---------------------------------------------------------

  static const _containers = {'moov', 'trak', 'mdia', 'minf', 'stbl'};

  /// Removes user metadata atoms (udta incl. (c)xyz location, meta) found
  /// directly in moov or in a trak, then fixes every stco/co64 chunk offset
  /// that points past the shrunken moov. Returns null for fragmented files
  /// (moof/mvex), 64-bit-size moov atoms and anything malformed. Timed
  /// metadata tracks (e.g. GPS streams) are NOT removed, see REQ-MEDIA-063.
  static Uint8List? stripMp4(Uint8List d) {
    if (!isMp4(d)) return null;
    // Top-level walk.
    final tops = <_Atom>[];
    var i = 0;
    while (i < d.length) {
      final a = _readAtom(d, i, d.length);
      if (a == null) return null;
      tops.add(a);
      i = a.end;
    }
    final moovs = tops.where((a) => a.type == 'moov').toList();
    if (moovs.length != 1) return null;
    final moov = moovs.single;
    if (moov.header != 8) return null;
    if (tops.any((a) => a.type == 'moof')) return null;

    // Build the new moov and collect the chunk-offset atoms' new positions.
    final removed = <_Atom>[];
    final ok = _collectRemovals(d, moov, 'moov', removed);
    if (!ok) return null;
    if (removed.isEmpty) return d;
    var delta = 0;
    for (final r in removed) {
      delta += r.end - r.start;
    }

    // Copy file with removals; moov-descendant containers get new sizes.
    final out = Uint8List(d.length - delta);
    final map = _OffsetMap(removed); // old offset -> new offset
    var w = 0;
    var cur = 0;
    final sorted = [...removed]..sort((a, b) => a.start.compareTo(b.start));
    for (final r in sorted) {
      out.setRange(w, w + r.start - cur, d, cur);
      w += r.start - cur;
      cur = r.end;
    }
    out.setRange(w, w + d.length - cur, d, cur);

    // Fix sizes of every ancestor container of a removed atom.
    final ancestors = <_Atom>{};
    void markAncestors(_Atom parent, String path) {
      var childOffset = parent.start + parent.header;
      while (childOffset < parent.end) {
        final c = _readAtom(d, childOffset, parent.end)!;
        if (_containers.contains(c.type)) {
          if (removed.any((r) => r.start >= c.start && r.end <= c.end)) {
            ancestors.add(c);
          }
          markAncestors(c, c.type);
        }
        childOffset = c.end;
      }
    }

    ancestors.add(moov);
    markAncestors(moov, 'moov');
    for (final a in ancestors) {
      final inside = removed
          .where((r) => r.start >= a.start && r.end <= a.end)
          .fold<int>(0, (s, r) => s + r.end - r.start);
      _w32(out, map.newOffset(a.start), a.end - a.start - inside);
    }

    // Shift chunk offsets that pointed after the removed atoms.
    final newMoov = map.newOffset(moov.start);
    final newMoovEnd =
        newMoov +
        (moov.end - moov.start) -
        removed.fold<int>(0, (s, r) => s + r.end - r.start);
    if (!_fixOffsets(out, newMoov + 8, newMoovEnd, map)) return null;
    return out;
  }

  static _Atom? _readAtom(Uint8List d, int o, int limit) {
    if (o + 8 > limit) return null;
    var size = _u32(d, o);
    var header = 8;
    if (size == 1) {
      if (o + 16 > limit) return null;
      size = _u64(d, o + 8);
      header = 16;
    } else if (size == 0) {
      size = limit - o;
    }
    if (size < header || o + size > limit) return null;
    return _Atom(_type(d, o + 4), o, o + size, header);
  }

  /// Collects udta/meta atoms under moov and its traks. False on malformed.
  static bool _collectRemovals(
    Uint8List d,
    _Atom parent,
    String path,
    List<_Atom> out,
  ) {
    var o = parent.start + parent.header;
    while (o < parent.end) {
      final c = _readAtom(d, o, parent.end);
      if (c == null) return false;
      if (c.type == 'mvex') return false; // fragmented
      if ((path == 'moov' || path == 'trak') &&
          (c.type == 'udta' || c.type == 'meta')) {
        out.add(c);
      } else if (path == 'moov' && c.type == 'trak') {
        if (!_collectRemovals(d, c, 'trak', out)) return false;
      }
      o = c.end;
    }
    return true;
  }

  static bool _fixOffsets(Uint8List out, int start, int end, _OffsetMap map) {
    var o = start;
    while (o < end) {
      final a = _readAtom(out, o, end);
      if (a == null) return false;
      if (_containers.contains(a.type)) {
        if (!_fixOffsets(out, a.start + a.header, a.end, map)) return false;
      } else if (a.type == 'stco' || a.type == 'co64') {
        final wide = a.type == 'co64';
        final n = _u32(out, a.start + 12);
        final w = wide ? 8 : 4;
        if (a.start + 16 + n * w > a.end) return false;
        for (var k = 0; k < n; k++) {
          final p = a.start + 16 + k * w;
          final v = wide ? _u64(out, p) : _u32(out, p);
          final nv = map.shiftOffset(v);
          if (wide) {
            _w64(out, p, nv);
          } else {
            if (nv > 0xFFFFFFFF) return false;
            _w32(out, p, nv);
          }
        }
      }
      o = a.end;
    }
    return true;
  }
}

class _Atom {
  _Atom(this.type, this.start, this.end, this.header);
  final String type;
  final int start;
  final int end;
  final int header;
}

class _OffsetMap {
  _OffsetMap(List<_Atom> removed)
    : _removed = ([...removed]..sort((a, b) => a.start.compareTo(b.start)));
  final List<_Atom> _removed;

  /// Position in the new file of an old offset that was not removed.
  int newOffset(int old) => shiftOffset(old);

  int shiftOffset(int old) {
    var s = 0;
    for (final r in _removed) {
      if (r.end <= old) s += r.end - r.start;
    }
    return old - s;
  }
}
