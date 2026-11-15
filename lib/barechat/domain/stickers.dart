// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_STICKERS
/// purpose: Sticker pack management — load, cache, send.
/// Inline emoji-like stickers rendered from lottie .tgs URLs.
// END_STICKERS
import 'dart:convert';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:flutter/foundation.dart';

class StickerPack {
  final String id;
  final String name;
  final List<Sticker> stickers;
  StickerPack({required this.id, required this.name, required this.stickers});
}

class Sticker {
  final String id;
  final String url; // mxc:// URI
  final String? mimetype;

  /// Room the pack this sticker belongs to lives in — needed to target a
  /// deletion (REQ-EMOJI-016) at the right room's state event.
  final String roomId;
  Sticker({
    required this.id,
    required this.url,
    this.mimetype,
    required this.roomId,
  });
}

class StickerService {
  final MatrixBackend _backend;
  List<StickerPack> _packs = [];

  StickerService(this._backend);

  List<StickerPack> get packs => _packs;

  /// The custom Matrix state-event type a room's emoji/sticker pack is
  /// stored under. Not the real MSC2545 `im.ponies.room_emotes` type —
  /// this codebase's own (pre-existing) choice, kept as-is here so reads
  /// and writes stay consistent with whatever's already on real rooms.
  static const packEventType = 'im.pony.halloween_emotes';

  /// purpose: Load sticker packs from room state (im.pony.halloween_emotes).
  Future<void> loadPacks(List<String> roomIds) async {
    _packs = [];
    // Read custom emoji state events from joined rooms (#3164)
    for (final roomId in roomIds.take(20)) {
      try {
        final json = await _backend.getStateEvent(roomId, packEventType);
        if (json == null || json.isEmpty || json == '{}') continue;
        final data = jsonDecode(json) as Map<String, dynamic>;
        final stickers = <Sticker>[];
        data.forEach((key, value) {
          if (value is Map && value['url'] != null) {
            final mime = value['mimetype']?.toString() ?? 'image/png';
            stickers.add(
              Sticker(
                id: key,
                url: value['url'].toString(),
                mimetype: mime,
                roomId: roomId,
              ),
            );
          }
        });
        if (stickers.isNotEmpty) {
          _packs.add(
            StickerPack(id: roomId, name: 'Room $roomId', stickers: stickers),
          );
        }
      } catch (e) {
        // One room's pack state failing to read/parse must not stop the
        // others from loading — but silently continuing left no trace at
        // all for a maintainer investigating a "room X's stickers never
        // show up" report.
        debugPrint(
          'StickerService: failed to load emoji pack for room $roomId: $e',
        );
      }
    }
  }

  /// REQ-EMOJI-016: permanently remove one emoji from [roomId]'s pack.
  ///
  /// `im.pony.halloween_emotes` (like MSC2545 packs generally) is a single
  /// Matrix *state* event per (room, state key) whose `content` is the
  /// whole shortcode→{url,mimetype} map — there is no per-emoji delete on
  /// the wire, only "replace the whole state event". So deletion here
  /// means: read the current content fresh (not from any local cache),
  /// drop the one key, and re-send the *entire* remaining map as a new
  /// state event under the same (event type, state key `""`). Because
  /// Matrix state events fully replace the previous content for that key
  /// (never merge), the dropped emoji is genuinely gone from room state —
  /// a subsequent sync/reload (by this client or any other) reads the new,
  /// smaller content and the emoji does not reappear.
  ///
  /// Throws on failure (e.g. insufficient power level) so the caller can
  /// surface a real error instead of silently no-opping.
  Future<void> deleteSticker(String roomId, String stickerId) async {
    final json = await _backend.getStateEvent(roomId, packEventType);
    if (json == null || json.isEmpty || json == '{}') {
      throw Exception('No emoji pack found for this room');
    }
    final data = jsonDecode(json) as Map<String, dynamic>;
    if (!data.containsKey(stickerId)) {
      // Already gone (e.g. deleted from another client) — nothing to do,
      // but refresh the in-memory view so the UI doesn't keep showing it.
      _removeFromCache(roomId, stickerId);
      return;
    }
    data.remove(stickerId);
    await _backend.sendStateEvent(roomId, packEventType, '', jsonEncode(data));
    _removeFromCache(roomId, stickerId);
  }

  void _removeFromCache(String roomId, String stickerId) {
    final idx = _packs.indexWhere((p) => p.id == roomId);
    if (idx == -1) return;
    final pack = _packs[idx];
    final remaining = pack.stickers.where((s) => s.id != stickerId).toList();
    if (remaining.isEmpty) {
      _packs.removeAt(idx);
    } else {
      _packs[idx] = StickerPack(
        id: pack.id,
        name: pack.name,
        stickers: remaining,
      );
    }
  }
}
