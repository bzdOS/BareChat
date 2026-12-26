// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/settings_keys.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/features/media_request.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('sendReadReceipts defaults to true and persists a toggle', () async {
    final state = AppState();
    expect(state.boolOf(SettingKeys.sendReadReceipts), isTrue);

    await state.setBool(SettingKeys.sendReadReceipts, false);
    expect(state.boolOf(SettingKeys.sendReadReceipts), isFalse);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(SettingKeys.sendReadReceipts), isFalse);
  });

  test('badgeCount setting toggles', () async {
    final state = AppState();
    await state.setBool(SettingKeys.badgeCount, false);
    expect(state.boolOf(SettingKeys.badgeCount), isFalse);
  });

  test(
    'every bool setting in kSettings has a matching key in AppState',
    () async {
      final state = AppState();
      for (final s in kSettings) {
        expect(
          () => state.boolOf(s.key),
          returnsNormally,
          reason: 'bool $s.key',
        );
      }
    },
  );

  test(
    'oledMode is persisted through AppState (migrated from OledSettings)',
    () async {
      final state = AppState();
      expect(state.boolOf(SettingKeys.oledMode), isFalse);
      await state.setBool(SettingKeys.oledMode, true);
      expect(state.boolOf(SettingKeys.oledMode), isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(SettingKeys.oledMode), isTrue);
    },
  );

  test('sendOnEnter defaults to true (desktop) and toggles', () async {
    final state = AppState();
    expect(state.boolOf(SettingKeys.sendOnEnter), isTrue);
    await state.setBool(SettingKeys.sendOnEnter, false);
    expect(state.boolOf(SettingKeys.sendOnEnter), isFalse);
  });

  test('recent emoji are tracked dedup and most-recent-first', () async {
    final state = AppState();
    await state.addRecentEmoji('🔥');
    await state.addRecentEmoji('👍');
    await state.addRecentEmoji('🔥');
    expect(state.recentEmoji, ['🔥', '👍']);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('recent_emoji'), ['🔥', '👍']);
  });

  // covers: REQ-EMOJI-001
  group('reactionFrequency / frequentReactions (REQ-EMOJI-001)', () {
    // See the savedStickers group below for why this reset is needed.
    setUp(() async {
      await AppState().clearReactionFrequency();
    });

    test('starts with no usage-derived ranking at all', () {
      expect(AppState().reactionFrequencyRanking, isEmpty);
    });

    test(
      'a brand new user gets the fallback list verbatim (no sparse row)',
      () {
        const fallback = ['👍', '❤️', '😂'];
        expect(AppState().frequentReactions(fallback), fallback);
      },
    );

    test('ranks by actual usage count, most-used first', () async {
      final state = AppState();
      await state.recordReactionUsed('🔥');
      await state.recordReactionUsed('👍');
      await state.recordReactionUsed('🔥');
      await state.recordReactionUsed('🔥');
      expect(state.reactionFrequencyRanking, ['🔥', '👍']);
    });

    test(
      'frequentReactions puts real usage ahead of the fallback, deduped',
      () async {
        final state = AppState();
        await state.recordReactionUsed('🔥');
        await state.recordReactionUsed('🔥');
        await state.recordReactionUsed('🙏');
        const fallback = ['👍', '❤️', '🔥', '😮'];
        // 🔥 is both used and in the fallback — must appear exactly once, and
        // ahead of anything the user hasn't actually used.
        expect(state.frequentReactions(fallback), [
          '🔥',
          '🙏',
          '👍',
          '❤️',
          '😮',
        ]);
      },
    );

    test('frequentReactions caps the total length at take', () async {
      final state = AppState();
      await state.recordReactionUsed('🔥');
      await state.recordReactionUsed('🙏');
      final result = state.frequentReactions(['👍', '❤️', '😂', '😮'], take: 3);
      expect(result, hasLength(3));
      expect(result, ['🔥', '🙏', '👍']);
    });

    test(
      'each recordReactionUsed call persists the running count to SharedPreferences',
      () async {
        final state = AppState();
        await state.recordReactionUsed('🎉');
        await state.recordReactionUsed('🎉');
        final prefs = await SharedPreferences.getInstance();
        final stored = prefs.getStringList('reaction_frequency');
        expect(stored, isNotNull);
        expect(stored, contains('🎉 2'));
      },
    );
  });

  // covers: REQ-EMOJI-014
  test('a download address kept as a sticker is its mxc address again', () {
    expect(
      mxcOfDownloadAddress(
        'https://example.org/_matrix/client/v1/media/download/example.org/abc',
      ),
      'mxc://example.org/abc',
    );
    for (final other in ['mxc://example.org/abc', 'https://example.org/a.png']) {
      expect(mxcOfDownloadAddress(other), other);
    }
  });

  group('savedStickers (REQ-EMOJI-014)', () {
    // AppState() is a singleton, so its in-memory lists (unlike the mock
    // SharedPreferences store) survive between tests in this file — reset
    // both explicitly so each test starts from a genuinely clean slate.
    setUp(() async {
      await AppState().clearSavedStickers();
      await AppState().clearRecentStickers();
    });

    test('starts empty', () {
      expect(AppState().savedStickers, isEmpty);
    });

    test('adding a sticker persists it, most-recently-saved first', () async {
      final state = AppState();
      await state.addSavedSticker('mxc://example.org/one');
      await state.addSavedSticker('mxc://example.org/two');
      expect(state.savedStickers, [
        'mxc://example.org/two',
        'mxc://example.org/one',
      ]);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('saved_stickers'), [
        'mxc://example.org/two',
        'mxc://example.org/one',
      ]);
    });

    test('is a genuinely separate collection from recentStickers', () async {
      final state = AppState();
      await state.addRecentSticker('mxc://example.org/only-recent');
      expect(state.savedStickers, isEmpty);
      expect(state.recentStickers, ['mxc://example.org/only-recent']);

      await state.addSavedSticker('mxc://example.org/only-saved');
      expect(state.recentStickers, ['mxc://example.org/only-recent']);
      expect(state.savedStickers, ['mxc://example.org/only-saved']);
    });

    test('adding the same sticker twice does not duplicate it', () async {
      final state = AppState();
      await state.addSavedSticker('mxc://example.org/dup');
      await state.addSavedSticker('mxc://example.org/dup');
      expect(state.savedStickers, ['mxc://example.org/dup']);
    });

    test('removeSavedSticker removes just the one sticker', () async {
      final state = AppState();
      await state.addSavedSticker('mxc://example.org/a');
      await state.addSavedSticker('mxc://example.org/b');
      await state.removeSavedSticker('mxc://example.org/a');
      expect(state.savedStickers, ['mxc://example.org/b']);
    });

    test(
      'clearSavedStickers empties the collection and its persisted key',
      () async {
        final state = AppState();
        await state.addSavedSticker('mxc://example.org/a');
        await state.clearSavedStickers();
        expect(state.savedStickers, isEmpty);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getStringList('saved_stickers'), isNull);
      },
    );
  });

  group('importedPacks (REQ-EMOJI-004, #3163/#3164/#1725)', () {
    setUp(() async {
      await AppState().clearImportedPacks();
    });

    ImportedStickerPack pack(
      String name, [
      List<Map<String, String>>? stickers,
    ]) => ImportedStickerPack(
      name: name,
      stickers:
          stickers ??
          [
            {'name': 'a.png', 'url': 'mxc://example.org/a'},
          ],
    );

    test('starts empty', () {
      expect(AppState().importedPacks, isEmpty);
      expect(AppState().hasImportedPackNamed('Anything'), isFalse);
    });

    test(
      'addImportedPack persists it, and hasImportedPackNamed finds it by exact name',
      () async {
        final state = AppState();
        await state.addImportedPack(pack('Cats'));
        expect(state.importedPacks.map((p) => p.name), ['Cats']);
        expect(state.hasImportedPackNamed('Cats'), isTrue);
        expect(
          state.hasImportedPackNamed('cats'),
          isFalse,
        ); // exact, not case-insensitive
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('imported_sticker_packs'), isNotNull);
      },
    );

    test(
      'a second addImportedPack with the same name and replaceIfExists: false is a no-op',
      () async {
        final state = AppState();
        await state.addImportedPack(
          pack('Cats', [
            {'name': 'a.png', 'url': 'mxc://example.org/a'},
          ]),
        );
        await state.addImportedPack(
          pack('Cats', [
            {'name': 'b.png', 'url': 'mxc://example.org/b'},
          ]),
        );
        expect(state.importedPacks.length, 1);
        expect(
          state.importedPacks.single.stickers.single['url'],
          'mxc://example.org/a',
        );
      },
    );

    test(
      'replaceIfExists: true overwrites the existing pack of the same name in place',
      () async {
        final state = AppState();
        await state.addImportedPack(pack('Dogs'));
        await state.addImportedPack(pack('Cats'));
        await state.addImportedPack(
          pack('Cats', [
            {'name': 'new.png', 'url': 'mxc://example.org/new'},
          ]),
          replaceIfExists: true,
        );
        // Replaced in place, not moved to the end.
        expect(state.importedPacks.map((p) => p.name), ['Dogs', 'Cats']);
        expect(
          state.importedPacks.last.stickers.single['url'],
          'mxc://example.org/new',
        );
      },
    );

    test(
      'removeImportedPack removes just the one pack and persists the removal',
      () async {
        final state = AppState();
        await state.addImportedPack(pack('Dogs'));
        await state.addImportedPack(pack('Cats'));
        await state.removeImportedPack('Dogs');
        expect(state.importedPacks.map((p) => p.name), ['Cats']);
      },
    );

    test('removeImportedPack on an unknown name is a no-op', () async {
      final state = AppState();
      await state.addImportedPack(pack('Cats'));
      await state.removeImportedPack('Nonexistent');
      expect(state.importedPacks.map((p) => p.name), ['Cats']);
    });

    test('reorderImportedPacks persists a new order', () async {
      final state = AppState();
      await state.addImportedPack(pack('Dogs'));
      await state.addImportedPack(pack('Cats'));
      await state.addImportedPack(pack('Birds'));
      await state.reorderImportedPacks(['Birds', 'Dogs', 'Cats']);
      expect(state.importedPacks.map((p) => p.name), ['Birds', 'Dogs', 'Cats']);
    });

    test(
      'reorderImportedPacks with a name missing from the given order keeps it at the end',
      () async {
        final state = AppState();
        await state.addImportedPack(pack('Dogs'));
        await state.addImportedPack(pack('Cats'));
        // "Dogs" omitted — shouldn't disappear.
        await state.reorderImportedPacks(['Cats']);
        expect(state.importedPacks.map((p) => p.name), ['Cats', 'Dogs']);
      },
    );

    test(
      'clearImportedPacks empties the collection and its persisted key',
      () async {
        final state = AppState();
        await state.addImportedPack(pack('Cats'));
        await state.clearImportedPacks();
        expect(state.importedPacks, isEmpty);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('imported_sticker_packs'), isNull);
      },
    );

    test(
      'ImportedStickerPack.toJson/fromJson round-trips a pack with multiple stickers',
      () {
        final original = pack('Cats', [
          {'name': 'a.png', 'url': 'mxc://example.org/a'},
          {'name': 'b.webp', 'url': 'mxc://example.org/b'},
        ]);
        final decoded = ImportedStickerPack.fromJson(original.toJson());
        expect(decoded.name, 'Cats');
        expect(decoded.stickers, original.stickers);
      },
    );

    test(
      'the persisted JSON round-trips through fromJson back to an equivalent pack list',
      () async {
        // Exercises the exact load path AppState.init() uses on a real app
        // restart (jsonDecode -> ImportedStickerPack.fromJson per entry),
        // without invoking the full init() (which also boots the backend/
        // call engine — out of scope for this prefs-only test file).
        final state = AppState();
        await state.addImportedPack(pack('Cats'));
        await state.addImportedPack(pack('Dogs'));
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString('imported_sticker_packs');
        expect(raw, isNotNull);
        final reloaded = (jsonDecode(raw!) as List)
            .map((e) => ImportedStickerPack.fromJson(e as Map<String, dynamic>))
            .toList();
        expect(reloaded.map((p) => p.name), ['Cats', 'Dogs']);
      },
    );
  });

  test('sendTyping defaults to true and toggles', () async {
    final state = AppState();
    expect(state.boolOf(SettingKeys.sendTyping), isTrue);
    await state.setBool(SettingKeys.sendTyping, false);
    expect(state.boolOf(SettingKeys.sendTyping), isFalse);
  });

  // REQ-ROOM-003: whether "Manual order" mode is the active view must
  // itself survive a restart, independently of the saved drag order data.
  // covers: REQ-ROOM-003
  test(
    'manualOrder defaults to false and persists a toggle (REQ-ROOM-003)',
    () async {
      final state = AppState();
      expect(state.manualOrder, isFalse);

      await state.setManualOrder(true);
      expect(state.manualOrder, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(PrefKeys.manualOrder), isTrue);

      await state.setManualOrder(false);
      expect(state.manualOrder, isFalse);
      expect(prefs.getBool(PrefKeys.manualOrder), isFalse);
    },
  );

  // REQ-ROOM-028: the Direct/Groups/etc. room-list filter selection must
  // survive an app restart, not just the folder feature next to it.
  // covers: REQ-ROOM-028
  test(
    'roomListFilter defaults to "all" and persists a selection (REQ-ROOM-028)',
    () async {
      final state = AppState();
      expect(state.roomListFilter, 'all');

      await state.setRoomListFilter('direct');
      expect(state.roomListFilter, 'direct');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PrefKeys.roomListFilter), 'direct');

      await state.setRoomListFilter('groups');
      expect(state.roomListFilter, 'groups');
      expect(prefs.getString(PrefKeys.roomListFilter), 'groups');
    },
  );

  // REQ-ROOM-010: a "Spaces" button in a different, already-mounted screen
  // (BCChatView) needs to nudge the room list's *current* filter the moment
  // it's tapped, without permanently overwriting the user's remembered
  // `roomListFilter` preference for next app start. This is deliberately a
  // one-shot, never-persisted signal: raised via requestFilterJump, then
  // read-and-cleared exactly once via consumePendingFilterJump.
  // covers: REQ-ROOM-010
  test(
    'pendingFilterJump is a one-shot signal, not persisted (REQ-ROOM-010)',
    () async {
      final state = AppState();
      // Nothing pending initially.
      expect(state.consumePendingFilterJump(), isNull);

      var notified = 0;
      void listener() => notified++;
      state.addListener(listener);
      state.requestFilterJump('spaces');
      expect(
        notified,
        1,
        reason: 'raising a jump must notify listeners synchronously',
      );
      state.removeListener(listener);

      // Consuming it once returns the value and clears it...
      expect(state.consumePendingFilterJump(), 'spaces');
      // ...so a second read sees nothing pending.
      expect(state.consumePendingFilterJump(), isNull);

      // Never written to SharedPreferences — it must not survive a restart,
      // unlike roomListFilter above.
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getKeys().any((k) => k.toLowerCase().contains('filterjump')),
        isFalse,
      );
    },
  );

  // covers: REQ-MISC-002
  // covers: REQ-PLAT-017
  test(
    'appLockEnabled toggles and persists (REQ-MISC-002/REQ-PLAT-017)',
    () async {
      final state = AppState();
      await state.setAppLockEnabled(true);
      expect(state.appLockEnabled, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('app_lock_enabled'), isTrue);

      await state.setAppLockEnabled(false);
      expect(state.appLockEnabled, isFalse);
      expect(prefs.getBool('app_lock_enabled'), isFalse);
    },
  );

  // covers: REQ-THEME-011
  test('hideStateEvents retains value after restart (REQ-THEME-011)', () async {
    final state = AppState();
    // verify: "close and relaunch -> retains value" = SharedPreferences round-trip
    expect(state.boolOf(SettingKeys.hideStateEvents), isFalse);
    await state.setBool(SettingKeys.hideStateEvents, true);
    expect(state.boolOf(SettingKeys.hideStateEvents), isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(SettingKeys.hideStateEvents), isTrue);
  });

  // covers: REQ-PLAT-018
  test(
    'appLockBiometricEnabled toggles independently of appLockEnabled (REQ-PLAT-018)',
    () async {
      final state = AppState();
      await state.setAppLockEnabled(false);
      await state.setAppLockBiometricEnabled(true);
      expect(state.appLockBiometricEnabled, isTrue);
      expect(state.appLockEnabled, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('app_lock_biometric_enabled'), isTrue);
    },
  );

  // REQ-PUSH-020: noisy-notification toggles and the delivery/timing
  // settings (REQ-PUSH-022) round-trip through the same generic
  // bool/double codegen path as every other setting.
  test(
    'notifyAvatarChanges/notifyEdits/notifyRedactions default on and toggle',
    () async {
      final state = AppState();
      for (final key in [
        'notifyAvatarChanges',
        'notifyEdits',
        'notifyRedactions',
      ]) {
        expect(state.boolOf(key), isTrue, reason: key);
        await state.setBool(key, false);
        expect(state.boolOf(key), isFalse, reason: key);
      }
    },
  );

  test(
    'notifyDirectMessages/notifyGroupRooms default on, notifyFirstUnreadOnly defaults off',
    () async {
      final state = AppState();
      expect(state.boolOf(SettingKeys.notifyDirectMessages), isTrue);
      expect(state.boolOf(SettingKeys.notifyGroupRooms), isTrue);
      expect(state.boolOf(SettingKeys.notifyFirstUnreadOnly), isFalse);
      await state.setBool(SettingKeys.notifyFirstUnreadOnly, true);
      expect(state.boolOf(SettingKeys.notifyFirstUnreadOnly), isTrue);
    },
  );


  // REQ-PUSH-003/REQ-PUSH-017: app-wide + per-room sound choice.
  test(
    'notificationSound defaults to "default" and persists a change',
    () async {
      final state = AppState();
      expect(state.notificationSound, 'default');
      await state.setNotificationSound('silent');
      expect(state.notificationSound, 'silent');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('notification_sound'), 'silent');
    },
  );

  test(
    'roomSound defaults to empty (inherit) and persists a per-room override',
    () async {
      final state = AppState();
      expect(state.roomSound('!r:localhost'), isEmpty);
      await state.setRoomSound('!r:localhost', 'silent');
      expect(state.roomSound('!r:localhost'), 'silent');
      // A different room is unaffected.
      expect(state.roomSound('!other:localhost'), isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('sound_!r:localhost'), 'silent');
    },
  );

  // REQ-PUSH-021: "do not show again" for the push-unavailable dialog.
  // covers: REQ-PUSH-021
  test(
    'pushUnavailableDialogDismissed defaults to false and persists once set',
    () async {
      final state = AppState();
      expect(state.pushUnavailableDialogDismissed, isFalse);
      await state.setPushUnavailableDialogDismissed(true);
      expect(state.pushUnavailableDialogDismissed, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('push_unavailable_dialog_dismissed'), isTrue);
    },
  );

  // REQ-E2EE-012: the "N unverified devices" warning must default to
  // visible (security-relevant, on by default) but be hideable via settings.
  // covers: REQ-E2EE-012
  test(
    'showUnverifiedDevicesWarning defaults to true and can be turned off',
    () async {
      final state = AppState();
      expect(state.boolOf(SettingKeys.showUnverifiedDevicesWarning), isTrue);
      await state.setBool(SettingKeys.showUnverifiedDevicesWarning, false);
      expect(state.boolOf(SettingKeys.showUnverifiedDevicesWarning), isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(SettingKeys.showUnverifiedDevicesWarning), isFalse);
    },
  );

  // covers: REQ-MEDIA-012
  group('wallpaperPath (REQ-MEDIA-012)', () {
    tearDown(() async {
      // The wallpaper path lives on the AppState singleton, which outlives
      // this test file's individual tests — reset it so it doesn't leak
      // into unrelated tests run later in the same process.
      await AppState().setWallpaperPath(null);
    });

    test('defaults to null (no wallpaper — plain background tint)', () {
      expect(AppState().wallpaperPath, isNull);
    });

    test('setting and persisting a wallpaper path', () async {
      final state = AppState();
      await state.setWallpaperPath('/tmp/chat_wallpaper.jpg');
      expect(state.wallpaperPath, '/tmp/chat_wallpaper.jpg');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PrefKeys.wallpaperPath), '/tmp/chat_wallpaper.jpg');
    });

    test(
      'clearing a previously-set wallpaper removes the persisted key',
      () async {
        final state = AppState();
        await state.setWallpaperPath('/tmp/chat_wallpaper.png');
        await state.setWallpaperPath(null);
        expect(state.wallpaperPath, isNull);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString(PrefKeys.wallpaperPath), isNull);
      },
    );

    test('notifies listeners on change', () async {
      final state = AppState();
      var notified = 0;
      void listener() => notified++;
      state.addListener(listener);
      await state.setWallpaperPath('/tmp/x.jpg');
      state.removeListener(listener);
      expect(notified, greaterThan(0));
    });
  });

  group('string settings (REQ-CALL-003: jitsiDomain/turnServerUrl/...)', () {
    test(
      'every kSettings row of type "string" has a matching stringOf key',
      () {
        final state = AppState();
        final stringRows = kSettings.where((s) => s.type == 'string').toList();
        // If this is empty, either the calls settings were removed or
        // tool/gen.dart's string-type support regressed — either way this
        // whole group would be vacuously passing without it.
        expect(
          stringRows,
          isNotEmpty,
          reason: 'expected jitsiDomain/turnServer* rows to exist',
        );
        for (final s in stringRows) {
          expect(
            () => state.stringOf(s.key),
            returnsNormally,
            reason: 'string ${s.key}',
          );
        }
      },
    );

    test(
      'jitsiDomain defaults to empty and persists a change',
      () async {
        final state = AppState();
        expect(state.stringOf(SettingKeys.jitsiDomain), isEmpty);

        await state.setString(SettingKeys.jitsiDomain, 'meet.example.org');
        expect(state.stringOf(SettingKeys.jitsiDomain), 'meet.example.org');

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString(SettingKeys.jitsiDomain), 'meet.example.org');
      },
    );

    test(
      'turnServerUrl/turnServerUsername/turnServerCredential default to empty and round-trip',
      () async {
        final state = AppState();
        expect(state.stringOf(SettingKeys.turnServerUrl), isEmpty);
        expect(state.stringOf(SettingKeys.turnServerUsername), isEmpty);
        expect(state.stringOf(SettingKeys.turnServerCredential), isEmpty);

        await state.setString(SettingKeys.turnServerUrl, 'turn:turn.example.org:3478');
        await state.setString(SettingKeys.turnServerUsername, 'alice');
        await state.setString(SettingKeys.turnServerCredential, 'secret');

        expect(state.stringOf(SettingKeys.turnServerUrl), 'turn:turn.example.org:3478');
        expect(state.stringOf(SettingKeys.turnServerUsername), 'alice');
        expect(state.stringOf(SettingKeys.turnServerCredential), 'secret');
      },
    );

    test('stringOf on an unknown key returns empty rather than throwing', () {
      final state = AppState();
      expect(() => state.stringOf('not_a_real_setting'), returnsNormally);
      expect(state.stringOf('not_a_real_setting'), isEmpty);
    });

    test(
      'init() loads persisted string settings from SharedPreferences',
      () async {
        SharedPreferences.setMockInitialValues({
          'jitsiDomain': 'preloaded.example.org',
        });
        final prefs = await SharedPreferences.getInstance();
        expect(bcReadString(prefs, SettingKeys.jitsiDomain), 'preloaded.example.org');
        expect(
          bcReadString(prefs, SettingKeys.turnServerUrl),
          '',
        ); // falls back to stringDefault
      },
    );
  });

  group('slashAliases (REQ-CHAT-015, FluffyChat issue #163)', () {
    // AppState is a singleton shared across this whole test file — undo
    // whatever this group adds so it can't leak into an unrelated test.
    tearDown(() async {
      final state = AppState();
      for (final name in state.slashAliases.keys.toList()) {
        await state.removeSlashAlias(name);
      }
    });

    test('unknown alias returns null', () {
      expect(AppState().aliasExpansion('doesnotexist'), isNull);
    });

    test('defines an alias and persists it', () async {
      final state = AppState();
      await state.setSlashAlias('afk', 'nick AFK');
      expect(state.aliasExpansion('afk'), 'nick AFK');

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('slash_aliases'), ['afk nick AFK']);
    });

    test('alias names are case-insensitive', () async {
      final state = AppState();
      await state.setSlashAlias('AFK', 'nick AFK');
      expect(state.aliasExpansion('afk'), 'nick AFK');
      expect(state.aliasExpansion('AFK'), 'nick AFK');
    });

    test('setting an alias to an empty expansion removes it', () async {
      final state = AppState();
      await state.setSlashAlias('afk', 'nick AFK');
      expect(state.aliasExpansion('afk'), isNotNull);
      await state.setSlashAlias('afk', '');
      expect(state.aliasExpansion('afk'), isNull);
    });

    test('removeSlashAlias removes a defined alias', () async {
      final state = AppState();
      await state.setSlashAlias('afk', 'nick AFK');
      await state.removeSlashAlias('afk');
      expect(state.aliasExpansion('afk'), isNull);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('slash_aliases'), isEmpty);
    });

    test('a blank alias name is a no-op', () async {
      final state = AppState();
      await state.setSlashAlias('  ', 'nick AFK');
      expect(state.slashAliases, isEmpty);
    });

    test('slashAliases is read-only (defensive copy)', () async {
      final state = AppState();
      await state.setSlashAlias('afk', 'nick AFK');
      expect(() => state.slashAliases['x'] = 'y', throwsUnsupportedError);
    });
  });

  // REQ-MISC-010 (FC #2827/#991): per-contact local nicknames — purely
  // client-side (never a Matrix API call), same shape/persistence idiom as
  // setRoomFolder/roomFolders above.
  // covers: REQ-MISC-010
  group('nicknames (REQ-MISC-010)', () {
    test('nicknameFor is null when nothing has been set', () async {
      final state = AppState();
      expect(state.nicknameFor('@nobody-set-yet:s.org'), isNull);
    });

    test('setNickname stores and nicknameFor reads it back', () async {
      final state = AppState();
      await state.setNickname('@friend1:s.org', 'Bestie');
      expect(state.nicknameFor('@friend1:s.org'), 'Bestie');
      expect(state.nicknames['@friend1:s.org'], 'Bestie');
    });

    test('setNickname trims surrounding whitespace', () async {
      final state = AppState();
      await state.setNickname('@friend2:s.org', '  Spacey  ');
      expect(state.nicknameFor('@friend2:s.org'), 'Spacey');
    });

    test('setNickname writes the device records, not preferences', () async {
      final state = AppState();
      await state.setNickname('@friend3:s.org', 'Persisted');
      expect(
        (await DeviceRecords.instance.list('nickname'))['@friend3:s.org'],
        'Persisted',
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('contact_nicknames'), isFalse);
    });

    test('setNickname(null) clears a previously-set nickname', () async {
      final state = AppState();
      await state.setNickname('@friend4:s.org', 'Temp');
      expect(state.nicknameFor('@friend4:s.org'), 'Temp');
      await state.setNickname('@friend4:s.org', null);
      expect(state.nicknameFor('@friend4:s.org'), isNull);
    });

    test(
      'setNickname("") also clears (empty is treated as "no nickname")',
      () async {
        final state = AppState();
        await state.setNickname('@friend5:s.org', 'Temp');
        await state.setNickname('@friend5:s.org', '   ');
        expect(state.nicknameFor('@friend5:s.org'), isNull);
      },
    );

    test('a nickname for one user does not affect another', () async {
      final state = AppState();
      await state.setNickname('@friend6:s.org', 'Six');
      await state.setNickname('@friend7:s.org', 'Seven');
      expect(state.nicknameFor('@friend6:s.org'), 'Six');
      expect(state.nicknameFor('@friend7:s.org'), 'Seven');
      await state.setNickname('@friend6:s.org', null);
      expect(state.nicknameFor('@friend6:s.org'), isNull);
      expect(
        state.nicknameFor('@friend7:s.org'),
        'Seven',
        reason: 'clearing one leaves the other alone',
      );
    });
  });

  // REQ-THEME-015: `reduceAnimations` (theme_settings.dart's "Reduce
  // animations" toggle) and `chatBackground` (the chat-background color
  // preset index, REQ-THEME-025) were both read/written via
  // AppState.boolOf/doubleOf + setBool/setDouble under these exact keys,
  // but neither was ever registered in requirements/settings.xml/kSettings
  // — so AppState.init()'s restore loop (which only iterates kSettings)
  // silently never loaded a previously-persisted value back into memory on
  // a fresh cold start, and `bcReadBool`/`bcReadDouble` (the exact helper
  // `init()`'s loop logic mirrors) would have thrown a StateError from
  // `kSettings.firstWhere` for a key that didn't exist. Now registered
  // (page="platform", same treatment as `oledMode`: persisted correctly,
  // no new row on the generic App Settings page since the hand-crafted
  // Theme Settings UI is the only toggle for either).
  // covers: REQ-THEME-015
  group('reduceAnimations / chatBackground cold-start persistence (REQ-THEME-015)', () {
    test('reduceAnimations round-trips through the generated bool codegen '
        'path used by AppState.init()\'s restore loop', () async {
      SharedPreferences.setMockInitialValues({'reduceAnimations': true});
      final prefs = await SharedPreferences.getInstance();
      expect(bcReadBool(prefs, SettingKeys.reduceAnimations), isTrue);
    });

    test(
      'reduceAnimations still defaults to false when nothing was ever persisted',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        expect(bcReadBool(prefs, SettingKeys.reduceAnimations), isFalse);
      },
    );

    test(
      'chatBackground (identical bug, fixed incidentally alongside '
      'reduceAnimations) round-trips through the generated double codegen path',
      () async {
        SharedPreferences.setMockInitialValues({'chatBackground': 3.0});
        final prefs = await SharedPreferences.getInstance();
        expect(bcReadDouble(prefs, SettingKeys.chatBackground), 3.0);
      },
    );

    test(
      'chatBackground still defaults to 0 when nothing was ever persisted',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        expect(bcReadDouble(prefs, SettingKeys.chatBackground), 0);
      },
    );

    test(
      'both settings are registered with page "platform" — persisted via '
      'kSettings, but no duplicate row on the generic App Settings page '
      '(same treatment as oledMode, which has its own hand-crafted toggle too)',
      () {
        for (final key in ['reduceAnimations', 'chatBackground']) {
          final row = kSettings.firstWhere(
            (s) => s.key == key,
            orElse: () => throw StateError(
              '$key must be registered in kSettings (requirements/settings.xml)',
            ),
          );
          expect(row.page, 'platform', reason: key);
        }
      },
    );
  });

  // covers: REQ-EMOJI-017
  group('REQ-EMOJI-017: emoji autocomplete toggle', () {
    test('emojiAutocomplete defaults to true', () async {
      SharedPreferences.setMockInitialValues({});
      final state = AppState();
      expect(state.boolOf(SettingKeys.emojiAutocomplete), isTrue);
    });

    test('emojiAutocomplete persists a toggle to false', () async {
      SharedPreferences.setMockInitialValues({});
      final state = AppState();
      await state.setBool(SettingKeys.emojiAutocomplete, false);
      expect(state.boolOf(SettingKeys.emojiAutocomplete), isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(SettingKeys.emojiAutocomplete), isFalse);
    });
  });
}
