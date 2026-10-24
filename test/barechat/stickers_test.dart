// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// Unit tests for StickerService (REQ-EMOJI-016: emoji pack deletion).
// Pure Dart logic against a fake MatrixBackend — no FFI, no widgets.
import 'dart:convert';

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/stickers.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records every state-event write and serves reads from an in-memory
/// (roomId, eventType, stateKey) -> content map, mirroring how a real
/// homeserver would store state events: sendStateEvent *replaces* whatever
/// was there before for that exact key, it never merges.
class _FakeBackend implements MatrixBackend {
  final Map<String, Map<String, dynamic>> _state = {};
  final List<String> sendCalls = [];

  String _key(String roomId, String eventType, String stateKey) =>
      '$roomId|$eventType|$stateKey';

  void seed(
    String roomId,
    String eventType,
    Map<String, dynamic> content, {
    String stateKey = '',
  }) {
    _state[_key(roomId, eventType, stateKey)] = content;
  }

  @override
  Future<String?> getStateEvent(String roomId, String eventType) async {
    // Real barechat_get_state_event merges every state-keyed event of this
    // type in the room — with this codebase's convention of always writing
    // under state key '', that's equivalent to just reading that one entry.
    final merged = <String, dynamic>{};
    for (final entry in _state.entries) {
      final parts = entry.key.split('|');
      if (parts[0] == roomId && parts[1] == eventType) {
        merged.addAll(entry.value);
      }
    }
    return merged.isEmpty ? null : jsonEncode(merged);
  }

  @override
  Future<String?> sendStateEvent(
    String roomId,
    String eventType,
    String stateKey,
    String contentJson,
  ) async {
    sendCalls.add('$roomId|$eventType|$stateKey|$contentJson');
    _state[_key(roomId, eventType, stateKey)] =
        jsonDecode(contentJson) as Map<String, dynamic>;
    return '\$event:localhost';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('StickerService.loadPacks', () {
    test('tags each sticker with the room its pack lives in', () async {
      final backend = _FakeBackend();
      backend.seed('!room:x', StickerService.packEventType, {
        'partyparrot': {'url': 'mxc://x/parrot', 'mimetype': 'image/gif'},
      });
      final service = StickerService(backend);
      await service.loadPacks(['!room:x']);
      expect(service.packs, hasLength(1));
      expect(service.packs.single.stickers.single.roomId, '!room:x');
      expect(service.packs.single.stickers.single.id, 'partyparrot');
    });

    test('rooms with no pack state event contribute nothing', () async {
      final backend = _FakeBackend();
      final service = StickerService(backend);
      await service.loadPacks(['!empty:x']);
      expect(service.packs, isEmpty);
    });

    // A per-room read/parse failure must not take down the whole load —
    // the other, healthy rooms' packs still need to show up.
    test(
      'one room failing to load does not stop the others from loading',
      () async {
        final backend = _ThrowingGetStateBackend(failingRoomId: '!broken:x');
        backend.seed('!room:x', StickerService.packEventType, {
          'partyparrot': {'url': 'mxc://x/parrot', 'mimetype': 'image/gif'},
        });
        final service = StickerService(backend);
        await service.loadPacks(['!broken:x', '!room:x']);
        expect(service.packs, hasLength(1));
        expect(service.packs.single.id, '!room:x');
      },
    );
  });

  // covers: REQ-EMOJI-016
  group('StickerService.deleteSticker (REQ-EMOJI-016)', () {
    test(
      'removes just the target emoji, re-sending the pack without it',
      () async {
        final backend = _FakeBackend();
        backend.seed('!room:x', StickerService.packEventType, {
          'partyparrot': {'url': 'mxc://x/parrot', 'mimetype': 'image/gif'},
          'thumbsup': {'url': 'mxc://x/thumbsup', 'mimetype': 'image/png'},
        });
        final service = StickerService(backend);
        await service.loadPacks(['!room:x']);

        await service.deleteSticker('!room:x', 'partyparrot');

        expect(backend.sendCalls, hasLength(1));
        // Re-read via the same path a fresh sync/reload would use — proves
        // the deletion is a real, full state-event replace, not just an
        // in-memory filter (see the fake's replace-not-merge semantics).
        final after = jsonDecode(
          (await backend.getStateEvent(
            '!room:x',
            StickerService.packEventType,
          ))!,
        );
        expect(after, {
          'thumbsup': {'url': 'mxc://x/thumbsup', 'mimetype': 'image/png'},
        });
      },
    );

    test(
      'updates the in-memory pack cache too, dropping an emptied pack entirely',
      () async {
        final backend = _FakeBackend();
        backend.seed('!room:x', StickerService.packEventType, {
          'partyparrot': {'url': 'mxc://x/parrot', 'mimetype': 'image/gif'},
        });
        final service = StickerService(backend);
        await service.loadPacks(['!room:x']);
        expect(service.packs, hasLength(1));

        await service.deleteSticker('!room:x', 'partyparrot');

        expect(service.packs, isEmpty);
      },
    );

    test(
      'deleting an emoji that is already gone is a no-op, not an error',
      () async {
        final backend = _FakeBackend();
        backend.seed('!room:x', StickerService.packEventType, {
          'thumbsup': {'url': 'mxc://x/thumbsup', 'mimetype': 'image/png'},
        });
        final service = StickerService(backend);
        await service.loadPacks(['!room:x']);

        await service.deleteSticker('!room:x', 'partyparrot');

        expect(backend.sendCalls, isEmpty); // never re-sent — nothing changed
      },
    );

    test('throws when the room has no pack at all', () async {
      final backend = _FakeBackend();
      final service = StickerService(backend);
      expect(
        () => service.deleteSticker('!empty:x', 'partyparrot'),
        throwsA(anything),
      );
    });

    test(
      'propagates a send failure (e.g. insufficient power level) as a real error',
      () async {
        final backend = _ThrowingSendBackend();
        backend.seed('!room:x', StickerService.packEventType, {
          'partyparrot': {'url': 'mxc://x/parrot', 'mimetype': 'image/gif'},
        });
        final service = StickerService(backend);
        await expectLater(
          service.deleteSticker('!room:x', 'partyparrot'),
          throwsA(anything),
        );
      },
    );
  });
}

class _ThrowingSendBackend extends _FakeBackend {
  @override
  Future<String?> sendStateEvent(
    String roomId,
    String eventType,
    String stateKey,
    String contentJson,
  ) async {
    throw Exception('M_FORBIDDEN: insufficient power level');
  }
}

class _ThrowingGetStateBackend extends _FakeBackend {
  final String failingRoomId;
  _ThrowingGetStateBackend({required this.failingRoomId});

  @override
  Future<String?> getStateEvent(String roomId, String eventType) {
    if (roomId == failingRoomId) throw Exception('network error');
    return super.getStateEvent(roomId, eventType);
  }
}
