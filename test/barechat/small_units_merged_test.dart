// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/features/calls.dart';
import 'package:barechat/barechat/features/clipboard_media.dart';
import 'package:barechat/barechat/features/dev_inspect_server.dart';
import 'package:barechat/barechat/features/linux_background.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/barechat/ui/widgets/url_preview.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Throwing extends FlutterSecureStorage {
  const _Throwing();
  @override
  Future<String?> read({
    required String key,
    dynamic iOptions,
    dynamic aOptions,
    dynamic lOptions,
    dynamic webOptions,
    dynamic mOptions,
    dynamic wOptions,
  }) => throw Exception('sk-test-fake');
  @override
  Future<void> write({
    required String key,
    required String? value,
    dynamic iOptions,
    dynamic aOptions,
    dynamic lOptions,
    dynamic webOptions,
    dynamic mOptions,
    dynamic wOptions,
  }) => throw Exception('sk-test-fake');
}

class _FakeBackend implements MatrixBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('agent_store_test.dart', () {
    test('mask never reveals the full key', () {
      final m = AgentStore.mask('sk-test-fake-1234567890');
      expect(m, isNot(contains('test-fake')));
      expect(m.endsWith('7890'), isTrue);
      expect(AgentStore.mask('short'), '••••');
    });

    test('storage failures are logged without the key', () async {
      final lines = <String>[];
      final old = debugPrint;
      debugPrint = (m, {wrapWidth}) => lines.add(m ?? '');
      addTearDown(() => debugPrint = old);
      final s = AgentStore(secure: const _Throwing());
      await s.saveKey('sk-test-fake');
      expect(await s.readKey(), isNull);
      expect(lines, isNotEmpty);
      expect(lines.where((l) => l.contains('sk-test-fake')), isEmpty);
    });
  });

  group('calls_test.dart', () {
    //

    group('CallConfig', () {
      test('experimentalVoip defaults to true', () {
        expect(CallConfig.experimentalVoip, true);
      });

      test('enableNewCalls defaults to true', () {
        expect(CallConfig.enableNewCalls, true);
      });
    });
  });

  group('clipboard_media_test.dart', () {
    // covers: REQ-CHAT-012
    // covers: REQ-MEDIA-005 C1
    group('ClipboardMedia.readImage', () {
      test(
        'never throws and returns null when clipboard access fails',
        () async {
          // The plain `flutter test` harness reports SystemClipboard.instance as
          // available (super_native_extensions' mock message channel context is
          // registered) but any actual read throws ("Native MessageChannel
          // 'ClipboardReader' not found") because no native platform is behind
          // it. REQ-MEDIA-014/015/033's paste handler must not crash the
          // composer over that — or over any other platform-level clipboard
          // failure — so readImage() is expected to swallow it and report
          // "nothing to paste" the same way it would for an empty clipboard.
          final result = await ClipboardMedia.readImage();
          expect(result, isNull);
        },
      );
    });
  });

  group('hs_list_json_copy_test.dart', () {
    // Homeserver list: JSON array of hostnames format + validation helper.
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init(loadWebConfigFile: false);
    });

    group('parseHomeserverListJson', () {
      test('accepts JSON array of hostnames', () {
        expect(parseHomeserverListJson('["matrix.example.org"]'), [
          'matrix.example.org',
        ]);
      });
      test('rejects bare URL', () {
        expect(parseHomeserverListJson('https://x.example.org'), isNull);
      });
      test('rejects array of non-strings', () {
        expect(parseHomeserverListJson('[42]'), isNull);
      });
      test('empty string returns empty list', () {
        expect(parseHomeserverListJson(''), <String>[]);
      });
      test('rejects bare hostname without brackets', () {
        expect(parseHomeserverListJson('matrix.example.org'), isNull);
      });
    });
  });

  group('inspect_activate_action_test.dart', () {
    /// `/activate` always chose a tap when a node had both a tap and a long press,
    /// so the context menu of a message bubble (opened by its long press) could not
    /// be reached from a script. The caller can now ask for the action by name.

    test('tap and longPress are the only names it accepts', () {
      expect(DevInspectServer.parseActivateAction('tap'), SemanticsAction.tap);
      expect(
        DevInspectServer.parseActivateAction('longPress'),
        SemanticsAction.longPress,
      );
      expect(DevInspectServer.parseActivateAction('scrollUp'), isNull);
      expect(DevInspectServer.parseActivateAction('Tap'), isNull);
      expect(DevInspectServer.parseActivateAction(''), isNull);
    });
  });

  group('linux_background_test.dart', () {
    //
    group('LinuxBackgroundController', () {
      test('singleton pattern', () {
        final a = LinuxBackgroundController();
        final b = LinuxBackgroundController();
        expect(a, same(b));
      });

      test('disposed after init + dispose cycle', () {
        final ctrl = LinuxBackgroundController();
        ctrl.init();
        expect(ctrl.enabled, true);
        ctrl.dispose();
        expect(ctrl.enabled, false);
      });
    });
  });

  group('notification_l10n_test.dart', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test(
      'group summary follows the Russian UI locale with plural forms',
      () async {
        final useCase = SyncUseCase(_FakeBackend());
        await AppState().setLocale('ru');
        expect(
          await useCase.groupSummaryText(65),
          '65 комнат с новыми сообщениями',
        );
        expect(
          await useCase.groupSummaryText(21),
          '21 комната с новыми сообщениями',
        );
        expect(
          await useCase.groupSummaryText(5),
          '5 комнат с новыми сообщениями',
        );
        expect(
          await useCase.groupSummaryText(3),
          '3 комнаты с новыми сообщениями',
        );
      },
    );

    test('group summary stays English under the English locale', () async {
      final useCase = SyncUseCase(_FakeBackend());
      await AppState().setLocale('en');
      expect(await useCase.groupSummaryText(1), '1 room with new messages');
      expect(await useCase.groupSummaryText(62), '62 rooms with new messages');
    });
  });

  group('redact_null_reason_test.dart', () {
    // barechat_redact must never be handed a NULL reason pointer: the native
    // side used to dereference it and crash the process (SIGSEGV) when a
    // reaction was removed without a reason.

    test('no reason is passed as the empty string, not null', () {
      expect(RustSdkBackend.redactReasonArg(null), '');
    });
    test('a given reason is passed through unchanged', () {
      expect(RustSdkBackend.redactReasonArg('spam'), 'spam');
      expect(RustSdkBackend.redactReasonArg(''), '');
    });
  });

  group('restart_sort_log_test.dart', () {
    test('restart sort log line has suffix and times, no user id or body', () {
      final rooms = [
        BCRoom('!abcdefgh:srv', name: 'secret name', joinedAtTime: 7),
        BCRoom(
          '!zzzzzz1:srv',
          latestEventTime: 5,
          latestEvent: BCEvent(
            '\$e',
            senderId: '@alice:srv',
            body: 'secret body',
            originServerTs: 5,
          ),
        ),
      ];
      final lines = restartSortLines('seed', rooms);
      expect(
        lines[0],
        'BCSORT seed ef:srv let=0 join=7 ev=null'.replaceFirst(
          'ef:srv',
          'gh:srv',
        ),
      );
      expect(
        lines[1],
        'BCSORT seed 1:srv let=5 join=0 ev=set'.replaceFirst('1:srv', 'z1:srv'),
      );
      final all = lines.join('\n');
      expect(all.contains('@alice'), isFalse);
      expect(all.contains('secret'), isFalse);
      expect(
        restartSortLines('seed', [
          for (var i = 0; i < 100; i++) BCRoom('!r$i:s'),
        ]).length,
        40,
      );
    });
  });

  group('url_preview_test.dart', () {
    //

    // covers: REQ-MEDIA-001
    group('UrlPreview', () {
      test('extractUrls finds https URLs', () {
        final urls = extractUrls('Check out https://example.com/path?q=1');
        expect(urls, hasLength(1));
        expect(urls.first, 'https://example.com/path?q=1');
      });

      test('extractUrls finds multiple URLs', () {
        final urls = extractUrls('a https://a.com b https://b.org/c');
        expect(urls, hasLength(2));
        expect(urls[0], 'https://a.com');
        expect(urls[1], 'https://b.org/c');
      });

      test('extractUrls ignores text without URLs', () {
        expect(extractUrls('hello world'), isEmpty);
      });

      test('extractUrls handles www subdomains', () {
        final urls = extractUrls('visit www.example.com');
        expect(urls, hasLength(1));
        expect(urls.first, contains('www.example.com'));
      });

      test('extractUrls handles edge cases', () {
        expect(extractUrls(''), isEmpty);
        expect(extractUrls('no dots here'), isEmpty);
      });
    });
  });
}
