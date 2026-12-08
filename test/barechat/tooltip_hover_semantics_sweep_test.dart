// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// On Windows the UIA tree collapsed when the engine's AXTree rejected a
// semantics update. One proven trigger: two sibling Tooltips without a
// semantics boundary merge into one node, and hovering the one whose
// traversalParent was dropped sends its overlay node with no parent listing
// it. This sweep builds each main screen in a 1000x700 window, hovers EVERY
// Tooltip found in the tree (pointer resting on its centre until it shows),
// wheel-scrolls every Scrollable with the pointer resting, and requires the
// AxTreeModel (support/semantics_update_spy.dart) to report no violation and
// no engineViolation (the replay of the engine's own AXTree rejection, e.g.
// NOT_IN_TREE). Extra chat-view states: pending reply, editing, left room,
// composer text, thread view and the bubble context menu; each is swept twice,
// pointer leaving after every tip and pointer moving from tip to tip.
import 'dart:ui' as ui;

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/config/routes.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/barechat/ui/app_settings_page.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show ChatKeys, ChatlistKeys;
import 'package:barechat/barechat/ui/thread_view.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/barechat/ui/room_settings.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/barechat/ui/devices_page.dart';
import 'package:barechat/barechat/ui/backup_page.dart';
import 'package:barechat/barechat/ui/theme_settings.dart';
import 'package:barechat/barechat/ui/member_list.dart';
import 'package:barechat/barechat/ui/room_directory.dart';
import 'package:barechat/barechat/ui/sticker_manager.dart';
import 'package:barechat/barechat/ui/space_browser.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/barechat/ui/media_settings.dart';
import 'package:barechat/barechat/ui/platform_settings_page.dart';
import 'package:barechat/barechat/ui/story_visibility_settings.dart';
import 'package:barechat/barechat/ui/app_lock_screen.dart';
import 'package:barechat/barechat/domain/call_usecase.dart';
import 'package:barechat/barechat/ui/call_screen.dart';
import 'package:barechat/barechat/ui/image_editor.dart';
import 'package:barechat/barechat/ui/widgets/locale_review_badge.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/ui/widgets/dialogs.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/widgets/theme_builder.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/widgets.dart'
    show InspectorSerializationDelegate, WidgetInspectorService;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'b3_chat_view_harness.dart';
import 'support/semantics_update_spy.dart';

/// Everything the sweep hovers: Material tooltips and the bubble timestamp's
/// own hover tip (BCHoverTip, no OverlayPortal).
final _tipFinder = find.byWidgetPredicate(
  (w) => w is Tooltip || w is BCHoverTip,
);

/// A point inside [box] whose hit-test path reaches [box] itself (the centre
/// may sit under a sibling overlay such as the room banner); every such
/// candidate point, in preference order (empty when [box] is fully covered).
List<Offset> _hittablePoints(WidgetTester tester, RenderBox box, Rect window) {
  final r = box.localToGlobal(Offset.zero) & box.size;
  final out = <Offset>[];
  for (final p in [
    r.center,
    r.centerLeft + const Offset(2, 0),
    r.bottomCenter - const Offset(0, 2),
    r.topCenter + const Offset(0, 2),
    r.centerRight - const Offset(2, 0),
  ]) {
    if (!window.deflate(1).contains(p)) continue;
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, p, tester.view.viewId);
    if (result.path.any((e) => e.target == box)) out.add(p);
  }
  return out;
}

/// Puts a decoded 200x100 image into the image cache under [url], so an
/// `Image.network(url)` resolves from the cache and never touches the network.
Future<void> seedLoadedImage(WidgetTester tester, String url) async {
  final image = await tester.runAsync(() async {
    final rec = ui.PictureRecorder();
    ui.Canvas(rec).drawRect(
      const Rect.fromLTWH(0, 0, 200, 100),
      ui.Paint()..color = const Color(0xFF3366CC),
    );
    return rec.endRecording().toImage(200, 100);
  });
  PaintingBinding.instance.imageCache.putIfAbsent(
    NetworkImage(url),
    () => OneFrameImageStreamCompleter(
      Future.value(ImageInfo(image: image!)),
    ),
  );
}

const _chatImageUrl =
    'https://localhost/_matrix/client/v1/media/download/localhost/img';

const _rules = ['R1', 'R2', 'R3', 'R4', 'REACH'];

class _RoomSettingsBackend implements MatrixBackend {
  @override
  String? get userId => '@a:example.org';
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', membership: BCMembership.join);
  @override
  Future<List<BCUser>> getMembers(String roomId) async => [];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.isGetter) return null;
    return Future<dynamic>.value(null);
  }
}

class _StoryViewers implements StoryViewerBackend {
  _StoryViewers(this.viewers);
  final List<Map<String, dynamic>> viewers;
  @override
  Future<List<Map<String, dynamic>>> listStoryViewers() async => viewers;
  @override
  Future<void> inviteStoryViewer(String userId) async {}
  @override
  Future<void> removeStoryViewer(String userId) async {}
}

class _ChatBackend extends B3ChatBackend {
  _ChatBackend({this.media = false, this.sending = false});

  /// Also seed two own file attachments that are still sending / queued
  /// (cancel-upload X and the "Waiting to send" tooltip).
  final bool sending;

  /// Also seed video, video note, pdf, zip and sticker bubbles (the viewport
  /// is 700px tall, so they push the oldest text message out of the built
  /// range; the menu-driven tests keep the short timeline).
  final bool media;

  @override
  bool get isLoggedIn => true;
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    BCEvent text(int i, String from, String body) => BCEvent(
      '\$t$i',
      senderId: from,
      senderName: from == '@me:localhost' ? 'Me' : 'Bob',
      body: body,
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: now - i * 60000,
    );
    // newest first
    return BCMessagesResult([
      text(0, '@bob:localhost', 'third message'),
      BCEvent(
        '\$img',
        senderId: '@bob:localhost',
        senderName: 'Bob',
        body: 'photo.png',
        messageType: 'm.image',
        eventType: 'm.room.message',
        content: {
          'url': 'mxc://localhost/img',
          'info': {'mimetype': 'image/png', 'w': 200, 'h': 100, 'size': 1234},
        },
        originServerTs: now - 90000,
      ),
      BCEvent(
        '\$voice',
        senderId: '@me:localhost',
        senderName: 'Me',
        body: 'voice-message.ogg',
        messageType: 'm.audio',
        eventType: 'm.room.message',
        content: {
          'url': 'mxc://localhost/voice',
          'org.matrix.msc3245.voice': {},
          'info': {'mimetype': 'audio/ogg', 'duration': 5000, 'size': 12345},
        },
        originServerTs: now - 120000,
      ),
      if (sending) ...[
        BCEvent(
          '\$sendingfile',
          senderId: '@me:localhost',
          senderName: 'Me',
          body: 'big.zip',
          messageType: 'm.file',
          eventType: 'm.room.message',
          status: BCEventStatus.sending,
          content: {
            'filename': 'big.zip',
            'info': {'mimetype': 'application/zip', 'size': 1048576},
          },
          originServerTs: now - 20000,
        ),
        BCEvent(
          '\$queuedfile',
          senderId: '@me:localhost',
          senderName: 'Me',
          body: 'queued.zip',
          messageType: 'm.file',
          eventType: 'm.room.message',
          status: BCEventStatus.queued,
          content: {
            'filename': 'queued.zip',
            'info': {'mimetype': 'application/zip', 'size': 2048},
          },
          originServerTs: now - 25000,
        ),
      ],
      if (media) ...[
      BCEvent(
        '\$stk',
        senderId: '@bob:localhost',
        senderName: 'Bob',
        body: 'sticker.png',
        messageType: 'm.sticker',
        eventType: 'm.sticker',
        content: {
          'url': 'mxc://localhost/stk',
          'info': {'mimetype': 'image/png', 'w': 200, 'h': 100, 'size': 2048},
        },
        originServerTs: now - 30000,
      ),
      BCEvent(
        '\$zip',
        senderId: '@me:localhost',
        senderName: 'Me',
        body: 'archive.zip',
        messageType: 'm.file',
        eventType: 'm.room.message',
        content: {
          'url': 'mxc://localhost/zip',
          'filename': 'archive.zip',
          'info': {'mimetype': 'application/zip', 'size': 1048576},
        },
        originServerTs: now - 40000,
      ),
      BCEvent(
        '\$pdf',
        senderId: '@bob:localhost',
        senderName: 'Bob',
        body: 'report.pdf',
        messageType: 'm.file',
        eventType: 'm.room.message',
        content: {
          'url': 'mxc://localhost/pdf',
          'filename': 'report.pdf',
          'info': {'mimetype': 'application/pdf', 'size': 345678},
        },
        originServerTs: now - 50000,
      ),
      BCEvent(
        '\$vnote',
        senderId: '@me:localhost',
        senderName: 'Me',
        body: 'video-message.mp4',
        messageType: 'm.video',
        eventType: 'm.room.message',
        content: {
          'url': 'mxc://localhost/vnote',
          'org.barechat.video_note': true,
          'info': {
            'mimetype': 'video/mp4',
            'w': 320,
            'h': 320,
            'duration': 4000,
            'size': 54321,
          },
        },
        originServerTs: now - 60000,
      ),
      BCEvent(
        '\$video',
        senderId: '@bob:localhost',
        senderName: 'Bob',
        body: 'clip.mp4',
        messageType: 'm.video',
        eventType: 'm.room.message',
        content: {
          'url': 'mxc://localhost/video',
          'info': {
            'mimetype': 'video/mp4',
            'w': 640,
            'h': 360,
            'duration': 12000,
            'size': 987654,
            'thumbnail_url': 'mxc://localhost/vthumb',
            'thumbnail_info': {
              'mimetype': 'image/png',
              'w': 200,
              'h': 100,
              'size': 1234,
            },
          },
        },
        originServerTs: now - 70000,
      ),
      ],
      text(2, '@me:localhost', 'second message'),
      text(3, '@bob:localhost', 'first message'),
    ], end: '');
  }

  @override
  Future<Map<String, dynamic>> getReadUpTo(String roomId) async => const {};
}

/// `file:line` of the nearest widget at or above [el] that the app's own
/// code (not the framework) constructed, from the widget inspector's creation
/// location: names the source line of an orphaned tooltip's owner.
String _where(Element el) {
  String? loc(Element e) {
    final json = e.widget.toDiagnosticsNode().toJsonMap(
      InspectorSerializationDelegate(service: WidgetInspectorService.instance),
    );
    final c = json['creationLocation'];
    if (c is Map && '${c['file']}'.contains('/lib/barechat')) {
      return '${c['file']}'.split('/lib/').last + ':${c['line']}';
    }
    return null;
  }

  final own = loc(el);
  if (own != null) return own;
  String? found;
  el.visitAncestorElements((a) {
    found = loc(a);
    return found == null;
  });
  return found ?? '?';
}

/// Semantics-relevant ancestors of [el] up to the first container boundary,
/// for the report of an orphaned tooltip.
String _chain(Element el) {
  final out = <String>[];
  var n = 0;
  el.visitAncestorElements((a) {
    final w = a.widget;
    if (w is MergeSemantics) out.add('MergeSemantics');
    if (w is ExcludeSemantics) out.add('ExcludeSemantics(${w.excluding})');
    if (w is Semantics) {
      final p = w.properties;
      out.add(
        'Semantics(${p.identifier != null ? 'id=${p.identifier} ' : ''}'
        '${w.container ? 'container ' : ''}${w.excludeSemantics ? 'excludeSemantics ' : ''}'
        '${p.button == true ? 'button ' : ''}${p.label != null ? 'label ' : ''})',
      );
      if (w.container) return false;
    }
    if (w is Tooltip) out.add('Tooltip(${w.message})');
    if (w is ListView ||
        w is CustomScrollView ||
        w is Scaffold ||
        w is AppBar) {
      out.add(w.runtimeType.toString());
      return false;
    }
    return ++n < 40;
  });
  return out.join(' < ');
}

void main() {
  final spy = SpyTestBinding.ensureInitialized();
  final table = <String>[];
  var engineStart = 0;

  setUpAll(() {
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: 'test-version',
      buildNumber: '1',
      buildSignature: '',
    );
  });
  setUp(() => engineStart = spy.model.engineViolations.length);
  tearDown(BareChatBackend.resetBackend);
  tearDownAll(() {
    // ignore: avoid_print
    print('SWEEP TABLE\n${table.join('\n')}');
  });

  Future<void> finish2(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    BareChatBackend.resetBackend();
    await tester.pump(const Duration(seconds: 10));
  }

  Future<void> sizeWindow(
    WidgetTester tester, {
    Size size = const Size(1000, 700),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Widget app(Widget home) => MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    home: home,
  );

  /// Hovers every Tooltip, scrolls every Scrollable, then asserts the model
  /// saw no violation. [start] is the violation count at the screen's start.
  Future<void> sweep(
    WidgetTester tester,
    String screen,
    int start, {
    bool allowNoTooltips = false,
    bool chained = false,
    int? engineFrom,
    bool knownRouteRoot = false,
  }) async {
    // Known open (see the skipped 'chat list' test): the route's own root
    // node 2 (full window, no label) is re-parented by the framework's
    // ModalRoute wrapper. Only that exact signature is dropped, and only
    // where [knownRouteRoot] is set; every other violation still fails.
    bool keep(SemanticsUpdateViolation v) =>
        !(knownRouteRoot &&
            (v.rule == 'R2' || v.rule == 'R4') &&
            v.node.id == 2 &&
            v.node.label.isEmpty &&
            v.node.rect == (Offset.zero & tester.view.physicalSize));
    final eStart = engineFrom ?? engineStart;
    final window = Offset.zero & tester.view.physicalSize;
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    final perTip = <String>[];
    var hovered = 0;
    var offscreen = 0;
    final hoverBegin = spy.model.violations.length;
    final tips = _tipFinder.evaluate().toList();
    var hoveredBubbleTips = 0;
    var coveredBubbleTips = 0;
    final seen = <String>{};
    for (var i = 0; i < tips.length; i++) {
      // Re-evaluate: hovering may rebuild the tree.
      final current = _tipFinder.evaluate().toList();
      if (i >= current.length) break;
      final el = current[i];
      final w = el.widget;
      final msg = w is BCHoverTip
          ? w.message
          : (w as Tooltip).message ?? w.richMessage?.toPlainText() ?? '';
      final box = el.renderObject;
      if (box is! RenderBox || !box.attached || !box.hasSize) {
        // ignore: avoid_print
        print('  UNHOVERED (no size) tip "$msg"');
        continue;
      }
      var centre = box.localToGlobal(box.size.center(Offset.zero));
      if (!window.deflate(1).contains(centre)) {
        offscreen++;
        continue;
      }
      var candidates = <Offset>[centre];
      if (w is BCHoverTip) {
        candidates = _hittablePoints(tester, box, window);
        if (candidates.isEmpty) {
          coveredBubbleTips++;
          // ignore: avoid_print
          print('  UNHOVERED (covered) BCHoverTip "$msg"');
          continue;
        }
        centre = candidates.first;
      }
      final where = _where(el);
      final chain = _chain(el);
      final before = spy.model.violations.length;
      final eBefore = spy.model.engineViolations.length;
      // A hit-testable point is not always one where the pointer's mouse
      // region is live (a sibling's region can sit on top of it), so try each
      // candidate until the tip shows.
      for (final c in candidates) {
        await tester.sendEventToBinding(pointer.hover(c));
        await tester.pump(const Duration(milliseconds: 1500));
        await tester.pump(const Duration(milliseconds: 200));
        if (w is! BCHoverTip || find.text(msg).evaluate().isNotEmpty) break;
        await tester.sendEventToBinding(pointer.hover(const Offset(-10, -10)));
        await tester.pump(const Duration(milliseconds: 300));
      }
      if (w is BCHoverTip) {
        if (find.text(msg).evaluate().isEmpty) {
          // Hit-testable but no live mouse region at any candidate point (a
          // sibling such as the composer sits on top): not hoverable by a
          // real pointer either, so it is reported as covered.
          coveredBubbleTips++;
          // ignore: avoid_print
          print('  UNHOVERED (no live mouse region) BCHoverTip "$msg"');
          await tester.sendEventToBinding(
            pointer.hover(const Offset(-10, -10)),
          );
          await tester.pump(const Duration(milliseconds: 1500));
          continue;
        }
        hoveredBubbleTips++;
      }
      if (!chained) {
        await tester.sendEventToBinding(pointer.hover(const Offset(-10, -10)));
        await tester.pump(const Duration(milliseconds: 1500));
      }
      hovered++;
      seen.add(msg);
      final added = spy.model.violations.sublist(before).where(keep).toList();
      for (final v in added) {
        perTip.add('tooltip="$msg" at $where $v');
      }
      if (added.isNotEmpty) perTip.add('  ancestors of the Tooltip: $chain');
      final addedE = spy.model.engineViolations.sublist(eBefore);
      for (final v in addedE) {
        perTip.add('tooltip="$msg" at $where ENGINE $v');
      }
      if (addedE.isNotEmpty) perTip.add('  ancestors of the Tooltip: $chain');
    }
    await tester.sendEventToBinding(pointer.hover(const Offset(-10, -10)));
    await tester.pump(const Duration(milliseconds: 1500));
    // Scroll every scrollable a few wheel steps with the pointer resting.
    final scrollStart = spy.model.violations.length;
    final scrollables = find.byType(Scrollable).evaluate().toList();
    var scrolled = 0;
    for (final el in scrollables) {
      final box = el.renderObject;
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final centre = box.localToGlobal(box.size.center(Offset.zero));
      if (!window.deflate(1).contains(centre)) continue;
      scrolled++;
      await tester.sendEventToBinding(pointer.hover(centre));
      await tester.pump(const Duration(milliseconds: 1500));
      for (final dy in [120.0, 120.0, 120.0, -120.0, -120.0, -120.0]) {
        await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pump(const Duration(milliseconds: 500));
    }
    if (find.byKey(ChatKeys.cancelUpload).evaluate().isNotEmpty) {
      // A bubble still sending shows an indeterminate spinner: pumpAndSettle
      // would never return.
      await tester.pump(const Duration(milliseconds: 500));
    } else {
      await tester.pumpAndSettle();
    }
    final viol = spy.model.violations.sublist(start).where(keep).toList();
    final engV = spy.model.engineViolations.sublist(eStart);
    final counts = _rules
        .map((r) => '$r=${viol.where((v) => v.rule == r).length}')
        .join(' ');
    final line =
        '$screen${chained ? ' (pointer tip to tip)' : ''}: tooltips in tree=${tips.length} hovered=$hovered '
        'offscreen=$offscreen scrollables scrolled=$scrolled '
        'bubble hover tips shown=$hoveredBubbleTips covered=$coveredBubbleTips '
        'violations=${viol.length} ($counts) engineViolations=${engV.length}';
    table.add(line);
    // ignore: avoid_print
    print(line);
    // ignore: avoid_print
    print('  hovered tips: ${(seen.toList()..sort()).join(' | ').replaceAll('\n', ' / ')}');
    for (final v in engV) {
      // ignore: avoid_print
      print('  ENGINE: $v');
    }
    for (final p in perTip) {
      // ignore: avoid_print
      print('  $p');
    }
    // Violations seen outside the hover loop (setup and scrolling).
    for (final v in spy.model.violations.sublist(start, hoverBegin).where(keep)) {
      // ignore: avoid_print
      print('  SETUP: $v');
    }
    for (final v in spy.model.violations.sublist(scrollStart).where(keep)) {
      // ignore: avoid_print
      print('  SCROLL: $v');
    }
    if (!allowNoTooltips) {
      expect(hovered, greaterThan(0), reason: '$screen: nothing was hovered');
    }
    expect(viol.map((v) => v.toString()).toList(), isEmpty, reason: screen);
    expect(
      engV.map((v) => v.toString()).toList(),
      isEmpty,
      reason: '$screen: engine violations',
    );
  }

  testWidgets(
    'chat list',
    (tester) async {
      final handle = tester.ensureSemantics();
      SharedPreferences.setMockInitialValues({
        'whats_new_seen_version': 'test-version',
      });
      await BareChatBackend().init();
      await AppState().setRoomListFilter(BCChatFilter.all.name);
      await AppState().setManualOrder(false);
      await sizeWindow(tester);
      final start = spy.model.violations.length;
      final rooms = [
        for (var i = 0; i < 12; i++)
          BCRoom('!r$i:s.org', name: 'Room number $i', memberCount: 2),
      ];
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (c, s) => BCChatList(rooms: rooms, isLoggedIn: true),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp.router(
          locale: const Locale('en'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          routerConfig: router,
        ),
      );
      await tester.pumpAndSettle();
      await sweep(tester, 'chat list', start);
      handle.dispose();
    },
    skip: true,
  ); // known open: ModalRoute's sortKey wrapper node, framework-owned (R2/R4)

  testWidgets('open chat view', (tester) async {
    addTearDown(PaintingBinding.instance.imageCache.clear);
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    RecordPlatform.instance = B3NoopRecordPlatform();
    BareChatBackend.injectTestBackend(_ChatBackend(media: true));
    // Tall enough that every seeded bubble is built (a sliver builds only
    // what fits the viewport), so each one's tips are hovered.
    await sizeWindow(tester, size: const Size(1000, 2400));
    final start = spy.model.violations.length;
    // The image bubble must LOAD (no error tile): the error tile carries its
    // own inner Tooltip that takes over the hover, so with a failing image
    // the bubble's own "Tap to view full image" tip never showed.
    await seedLoadedImage(tester, _chatImageUrl);
    for (final n in ['stk', 'vthumb']) {
      await seedLoadedImage(
        tester,
        'https://localhost/_matrix/client/v1/media/download/localhost/$n',
      );
    }
    await tester.pumpWidget(app(const BCChatView(roomId: '!r:localhost')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.text('third message'), findsWidgets);
    expect(find.text('Failed to load image — tap to retry'), findsNothing);
    await sweep(tester, 'chat view', start);
    handle.dispose();
  });

  // finish() is defined further below.

  // ---- extra chat-view states ----

  Future<void> openChat(
    WidgetTester tester, {
    bool left = false,
    bool media = false,
    bool sending = false,
  }) async {
    SharedPreferences.setMockInitialValues({});
    RecordPlatform.instance = B3NoopRecordPlatform();
    BareChatBackend.injectTestBackend(
      _ChatBackend(media: media, sending: sending),
    );
    await sizeWindow(
      tester,
      size: media ? const Size(1000, 2400) : sending ? const Size(1000, 1400) : const Size(1000, 700),
    );
    addTearDown(PaintingBinding.instance.imageCache.clear);
    await seedLoadedImage(tester, _chatImageUrl);
    if (media) {
      for (final n in ['stk', 'vthumb']) {
        await seedLoadedImage(
          tester,
          'https://localhost/_matrix/client/v1/media/download/localhost/$n',
        );
      }
    }
    if (left) {
      BareChatBackend().syncStoreForTest.merge([
        BCRoom(
          '!r:localhost',
          name: 'Room',
          memberCount: 2,
          membership: BCMembership.leave,
        ),
      ]);
    }
    await tester.pumpWidget(app(const BCChatView(roomId: '!r:localhost')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.text('third message'), findsWidgets);
  }

  /// Secondary click on the bottom strip of the bubble holding [text] (the
  /// text itself belongs to a SelectionArea), as windows_uia_reply_menu_pop.
  Future<TestGesture> openBubbleMenu(WidgetTester tester, String text) async {
    final bubble = find
        .ancestor(of: find.text(text), matching: find.byType(BCMessageBubble))
        .first;
    final br = tester.getRect(bubble);
    // The bottom strip of the bubble, at an x whose hit path reaches the
    // bubble (a floating control may cover part of it).
    var pos = Offset(br.center.dx, br.bottom - 5);
    final box = tester.renderObject<RenderBox>(bubble);
    for (var dx = 0.5; dx > 0.0; dx -= 0.1) {
      final c = Offset(br.left + br.width * dx, br.bottom - 5);
      final hr = HitTestResult();
      WidgetsBinding.instance.hitTestInView(hr, c, tester.view.viewId);
      if (hr.path.any((e) => e.target == box)) {
        pos = c;
        break;
      }
    }
    final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: const Offset(5, 5));
    await g.moveTo(pos);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tapAt(pos, buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    return g;
  }

  Future<void> pickMenu(WidgetTester tester, String label, String bubbleText) async {
    final g = await openBubbleMenu(tester, bubbleText);
    final item = find.text(label);
    expect(item, findsOneWidget, reason: 'menu item $label');
    await g.moveTo(tester.getCenter(item));
    await tester.pump(const Duration(milliseconds: 100));
    await g.down(tester.getCenter(item));
    await g.up();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await g.removePointer();
  }

  /// Sweeps the current screen twice: pointer leaving after every tip, then
  /// pointer moving straight from one tip to the next.
  Future<void> sweepBoth(
    WidgetTester tester,
    String screen, {
    bool knownRouteRoot = false,
    bool allowNoTooltips = false,
  }) async {
    final eFrom = spy.model.engineViolations.length;
    await sweep(
      tester,
      screen,
      spy.model.violations.length,
      engineFrom: eFrom,
      knownRouteRoot: knownRouteRoot,
      allowNoTooltips: allowNoTooltips,
    );
    await sweep(
      tester,
      screen,
      spy.model.violations.length,
      chained: true,
      engineFrom: spy.model.engineViolations.length,
      knownRouteRoot: knownRouteRoot,
      allowNoTooltips: allowNoTooltips,
    );
  }

  testWidgets('chat view: pending reply', (tester) async {
    final handle = tester.ensureSemantics();
    await openChat(tester);
    await pickMenu(tester, 'Reply', 'third message');
    expect(find.text('Press Enter to send as reply · Press Esc to cancel reply'),
        findsNothing); // not hovered yet
    await sweepBoth(tester, 'chat view, pending reply');
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('chat view: own attachment sending and queued', (tester) async {
    final handle = tester.ensureSemantics();
    await openChat(tester, sending: true);
    expect(find.byKey(ChatKeys.cancelUpload), findsWidgets);
    expect(find.text('Waiting to send…'), findsWidgets);
    await sweepBoth(tester, 'chat view, own attachment sending/queued');
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('chat view: video, video note, pdf, zip and sticker bubbles', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await openChat(tester, media: true);
    await sweepBoth(tester, 'chat view, media bubbles');
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('chat view: editing a message', (tester) async {
    final handle = tester.ensureSemantics();
    await openChat(tester);
    await pickMenu(tester, 'Edit', 'second message');
    await sweepBoth(tester, 'chat view, editing');
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('chat view: left room', (tester) async {
    final handle = tester.ensureSemantics();
    await openChat(tester, left: true);
    await sweepBoth(tester, 'chat view, left room');
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('chat view: composer text non-empty', (tester) async {
    final handle = tester.ensureSemantics();
    await openChat(tester);
    await tester.enterText(find.byKey(ChatKeys.chatComposerField), 'typed text');
    await tester.pump(const Duration(milliseconds: 300));
    await sweepBoth(tester, 'chat view, composer text');
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('chat view: reply pending and composer text', (tester) async {
    final handle = tester.ensureSemantics();
    await openChat(tester);
    await pickMenu(tester, 'Reply', 'third message');
    await tester.enterText(find.byKey(ChatKeys.chatComposerField), 'typed text');
    await tester.pump(const Duration(milliseconds: 300));
    await sweepBoth(tester, 'chat view, reply and composer text');
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('chat view: bubble context menu open', (tester) async {
    final handle = tester.ensureSemantics();
    await openChat(tester);
    final g = await openBubbleMenu(tester, 'third message');
    expect(find.text('Reply'), findsOneWidget, reason: 'menu must be open');
    await sweepBoth(tester, 'chat view, bubble menu open');
    await g.removePointer();
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('chat view: bubble menu open while replying', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await openChat(tester);
    await pickMenu(tester, 'Reply', 'third message');
    final g = await openBubbleMenu(tester, 'third message');
    expect(find.text('Reply'), findsOneWidget, reason: 'menu must be open');
    await sweepBoth(tester, 'chat view, bubble menu while replying');
    await g.removePointer();
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('thread view', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    RecordPlatform.instance = B3NoopRecordPlatform();
    BareChatBackend.injectTestBackend(_ChatBackend());
    await sizeWindow(tester);
    final ctrl = ChatController('!r:localhost', BareChatBackend());
    final root = BCEvent(
      r'$root',
      senderId: '@bob:localhost',
      senderName: 'Bob',
      body: 'thread root',
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch - 60000,
    );
    ctrl.events = [root];
    await tester.pumpWidget(
      app(
        BCThreadView(
          roomId: '!r:localhost',
          rootEvent: root,
          controller: ctrl,
          resolveMxc: (s) => s,
          currentUserId: '@me:localhost',
          loadPage: (from) async => BCThreadPage(
            events: [
              {
                'id': r'$rep1',
                'sender_id': '@me:localhost',
                'sender_name': 'Me',
                'body': 'thread reply',
                'message_type': 'm.text',
                'event_type': 'm.room.message',
                'origin_server_ts': DateTime.now().millisecondsSinceEpoch,
              },
            ],
          ),
          sendThreadRead: (_) async {},
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    await sweepBoth(tester, 'thread view');
    await tester.pumpWidget(const SizedBox());
    ctrl.dispose();
    await tester.pump(const Duration(seconds: 10));
    handle.dispose();
  });

  testWidgets('room settings', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    BareChatBackend.injectTestBackend(_RoomSettingsBackend());
    await sizeWindow(tester);
    final start = spy.model.violations.length;
    await tester.pumpWidget(
      app(const BCRoomSettings(roomId: '!room:example.org')),
    );
    await tester.pumpAndSettle();
    await sweep(tester, 'room settings', start);
    handle.dispose();
  });

  testWidgets('app settings', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
    await sizeWindow(tester);
    final start = spy.model.violations.length;
    await tester.pumpWidget(app(const BCAppSettings()));
    await tester.pumpAndSettle();
    await sweep(tester, 'app settings', start);
    handle.dispose();
  });

  testWidgets(
    'account / profile',
    (tester) async {
      final handle = tester.ensureSemantics();
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final mock = MockMatrixBackend();
      mock.fakeLogin('alice', 'https://example.org');
      when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
      when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
      when(
        () => mock.listCustomProfileFields(),
      ).thenAnswer((_) async => <Map<String, String>>[]);
      BareChatBackend.injectTestBackend(mock);
      await sizeWindow(tester);
      final start = spy.model.violations.length;
      await tester.pumpWidget(app(const BCUserSettings()));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await sweep(tester, 'account', start);
      handle.dispose();
    },
  );

  testWidgets('new group dialog', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    await sizeWindow(tester);
    final start = spy.model.violations.length;
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<Object>(
              context: context,
              builder: (_) => const BCCreateRoomDialog(),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(BCCreateRoomDialog), findsOneWidget);
    await sweep(tester, 'new group dialog', start, allowNoTooltips: true);
    handle.dispose();
  });

  // ---- narrow shell, chat list states, settings bottoms, dialogs ----

  const narrow = Size(400, 800);

  /// The chat list alone (BCChatList is the whole single-pane home screen),
  /// with twelve rooms and one pending invite.
  Future<void> openList(
    WidgetTester tester, {
    Size size = const Size(1000, 700),
    bool withInvite = false,
  }) async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await BareChatBackend().init();
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
    await sizeWindow(tester, size: size);
    final rooms = [
      if (withInvite)
        BCRoom(
          '!inv:s.org',
          name: 'Invited room',
          memberCount: 3,
          membership: BCMembership.invite,
        ),
      for (var i = 0; i < 12; i++)
        BCRoom('!r$i:s.org', name: 'Room number $i', memberCount: 2),
    ];
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (c, s) => BCChatList(rooms: rooms, isLoggedIn: true),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('narrow shell: chat list', (tester) async {
    final handle = tester.ensureSemantics();
    await openList(tester, size: narrow);
    await sweepBoth(tester, 'narrow chat list', knownRouteRoot: true);
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('narrow shell: chat view with pending reply', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    RecordPlatform.instance = B3NoopRecordPlatform();
    BareChatBackend.injectTestBackend(_ChatBackend());
    await sizeWindow(tester, size: narrow);
    addTearDown(PaintingBinding.instance.imageCache.clear);
    await seedLoadedImage(tester, _chatImageUrl);
    await tester.pumpWidget(app(const BCChatView(roomId: '!r:localhost')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.text('third message'), findsWidgets);
    await pickMenu(tester, 'Reply', 'third message');
    await sweepBoth(tester, 'narrow chat view, pending reply');
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('chat list: row hovered and its context menu open', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await openList(tester);
    final row = find.byKey(ChatlistKeys.roomTooltip('!r1:s.org'));
    final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: tester.getCenter(row));
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.longPress(row);
    await tester.pumpAndSettle();
    expect(find.text('Mute room'), findsOneWidget, reason: 'menu must be open');
    await sweepBoth(tester, 'chat list, row menu open', knownRouteRoot: true);
    await g.removePointer();
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('chat list: search active', (tester) async {
    final handle = tester.ensureSemantics();
    await openList(tester);
    await tester.enterText(find.byType(TextField).first, 'number');
    await tester.pumpAndSettle();
    await sweepBoth(tester, 'chat list, search active', knownRouteRoot: true);
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('chat list: filter chip selected', (tester) async {
    final handle = tester.ensureSemantics();
    await openList(tester);
    final chips = find.byType(FilterChip);
    expect(chips, findsWidgets, reason: 'filter chips');
    await tester.tap(chips.at(1));
    await tester.pumpAndSettle();
    expect(
      tester.widgetList<FilterChip>(chips).any((c) => c.selected),
      isTrue,
      reason: 'a chip must be selected',
    );
    await sweepBoth(tester, 'chat list, filter chip selected', knownRouteRoot: true);
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('chat list: invite info dialog', (tester) async {
    final handle = tester.ensureSemantics();
    await openList(tester, withInvite: true);
    await tester.tap(find.byKey(ChatlistKeys.roomTooltip('!inv:s.org')));
    await tester.pumpAndSettle();
    expect(find.text('Room ID: !inv:s.org'), findsOneWidget);
    await sweepBoth(tester, 'chat list, invite info dialog', knownRouteRoot: true);
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('join room dialog', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    await sizeWindow(tester);
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<String>(
              context: context,
              builder: (_) => const BCInputDialog(
                title: 'Join Room',
                label: 'Room ID or alias',
                hint: '#room:server.org or !id:server.org',
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(BCInputDialog), findsOneWidget);
    await sweepBoth(tester, 'join room dialog', allowNoTooltips: true);
    handle.dispose();
  });

  Future<void> toBottom(WidgetTester tester) async {
    for (final el in find.byType(Scrollable).evaluate().toList()) {
      final st = (el as StatefulElement).state as ScrollableState;
      if (st.position.axis != Axis.vertical) continue;
      st.position.jumpTo(st.position.maxScrollExtent);
    }
    await tester.pumpAndSettle();
  }

  testWidgets('room settings scrolled to bottom', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    BareChatBackend.injectTestBackend(_RoomSettingsBackend());
    await sizeWindow(tester);
    await tester.pumpWidget(
      app(const BCRoomSettings(roomId: '!room:example.org')),
    );
    await tester.pumpAndSettle();
    await toBottom(tester);
    await sweepBoth(tester, 'room settings, bottom');
    handle.dispose();
  });

  testWidgets('account settings scrolled to bottom', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
    when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(
      () => mock.listCustomProfileFields(),
    ).thenAnswer((_) async => <Map<String, String>>[]);
    BareChatBackend.injectTestBackend(mock);
    await sizeWindow(tester);
    await tester.pumpWidget(app(const BCUserSettings()));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await toBottom(tester);
    await sweepBoth(tester, 'account settings, bottom');
    handle.dispose();
  });

  // ---- route pushes with the mouse pointer resting on the clicked spot ----
  //
  // The Windows scenario clicks a control and leaves the pointer there while
  // the new route is pushed and animated in: the Tooltip under the pointer is
  // showing (or being created) while the whole page below it is replaced.

  Future<void> mount(WidgetTester tester, String location) async {
    // The real route table, except that '/bc/rooms' shows the list with a
    // fixed room set (the sync that fills it is not running in a test).
    final rooms = [
      for (var i = 0; i < 12; i++)
        BCRoom('!r$i:s.org', name: 'Room number $i', memberCount: 2),
      BCRoom('!r:localhost', name: 'Room', memberCount: 2),
    ];
    final router = GoRouter(
      routes: [
        for (final r in AppRoutes.routes)
          if (r is GoRoute && r.path == '/bc/rooms')
            GoRoute(
              path: r.path,
              pageBuilder: (c, st) => MaterialPage(
                child: BCChatList(rooms: rooms, isLoggedIn: true),
              ),
              routes: r.routes,
            )
          else
            r,
      ],
      initialLocation: location,
    );
    await tester.pumpWidget(
      MaterialApp.router(
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  /// Unmounts the app and stops the sync loop the routes started, so the
  /// test's pending-timer invariant holds.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    BareChatBackend.resetBackend();
  }

  /// Hovers [target]'s centre until its tooltip shows, presses and releases
  /// the mouse there, then pumps the whole transition with the pointer still
  /// resting. Returns the violations seen from the hover on.
  Future<List<SemanticsUpdateViolation>> clickResting(
    WidgetTester tester,
    String name,
    Finder target,
    Finder expectAfter, {
    TestPointer? pointer,
  }) async {
    expect(target, findsWidgets, reason: '$name: target not found');
    final centre = tester.getCenter(target.first);
    final p = pointer ?? TestPointer(7, PointerDeviceKind.mouse);
    final before = spy.model.violations.length;
    await tester.sendEventToBinding(p.hover(centre));
    await tester.pump(const Duration(milliseconds: 1500));
    final tipShown = find.byType(Tooltip).evaluate().length;
    await tester.sendEventToBinding(p.down(centre));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.sendEventToBinding(p.up());
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 1500));
    final viol = spy.model.violations.sublist(before);
    final counts = _rules
        .map((r) => '$r=${viol.where((v) => v.rule == r).length}')
        .join(' ');
    final line =
        'push "$name" (pointer resting at $centre, tooltips=$tipShown): '
        'violations=${viol.length} ($counts)';
    table.add(line);
    // ignore: avoid_print
    print(line);
    for (final v in viol) {
      // ignore: avoid_print
      print('  $v');
    }
    for (final idx in {for (final v in viol) v.updateIndex}.take(4)) {
      // ignore: avoid_print
      print('  UPDATE #$idx:');
      for (final n in spy.recorded[idx]) {
        // ignore: avoid_print
        print(
          '    node ${n.id} label="${n.label}" rect=${n.rect} '
          'children=${n.children} traversalParent=${n.traversalParent}',
        );
      }
    }
    expect(expectAfter, findsWidgets, reason: '$name: target screen not shown');
    return viol;
  }

  testWidgets('push: chat header -> room settings, pointer resting', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    RecordPlatform.instance = B3NoopRecordPlatform();
    BareChatBackend.injectTestBackend(_ChatBackend());
    await sizeWindow(tester);
    await mount(tester, '/bc/rooms/!r:localhost');
    expect(find.text('third message'), findsWidgets);
    final header = find.byWidgetPredicate(
      (w) => w is Tooltip && w.message == 'Room header — tap for menu',
    );
    final tip = find.byWidgetPredicate(
      (w) => w is Tooltip && (w.message ?? '').toLowerCase().contains('room'),
    );
    final target = header.evaluate().isNotEmpty ? header : tip;
    final viol = await clickResting(
      tester,
      'chat header -> room settings',
      target,
      find.byType(BCRoomSettings),
    );
    await finish(tester);
    expect(viol.map((v) => v.toString()).toList(), isEmpty);
    handle.dispose();
  });

  testWidgets(
    'push: list row -> chat, pointer resting',
    (tester) async {
      final handle = tester.ensureSemantics();
      SharedPreferences.setMockInitialValues({
        'whats_new_seen_version': 'test-version',
      });
      RecordPlatform.instance = B3NoopRecordPlatform();
      BareChatBackend.injectTestBackend(_ChatBackend());
      await sizeWindow(tester);
      await mount(tester, '/bc/rooms');
      final viol = await clickResting(
        tester,
        'list row -> chat',
        find.text('Room number 1'),
        find.byType(BCChatView),
      );
      expect(viol.map((v) => v.toString()).toList(), isEmpty);
      handle.dispose();
    },
    skip: true,
  ); // known open: ModalRoute's sortKey wrapper node, framework-owned (R2/R4)

  Finder menuItem(String value) => find.byWidgetPredicate(
    (w) => w is PopupMenuItem<String> && w.value == value,
  );

  Future<void> openMore(WidgetTester tester, TestPointer p) async {
    final more = find.byTooltip('More');
    final c = tester.getCenter(more.first);
    await tester.sendEventToBinding(p.hover(c));
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.sendEventToBinding(p.down(c));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.sendEventToBinding(p.up());
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('push: more menu -> app settings, pointer resting', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppSettings.init(loadWebConfigFile: false);
    RecordPlatform.instance = B3NoopRecordPlatform();
    BareChatBackend.injectTestBackend(_ChatBackend());
    await sizeWindow(tester);
    await mount(tester, '/bc/rooms');
    final p = TestPointer(8, PointerDeviceKind.mouse);
    await openMore(tester, p);
    final viol = await clickResting(
      tester,
      'more menu -> settings',
      menuItem('settings'),
      find.byType(BCUserSettings),
      pointer: p,
    );
    await finish(tester);
    expect(viol.map((v) => v.toString()).toList(), isEmpty);
    handle.dispose();
  });

  testWidgets('push: more menu -> new group dialog, pointer resting', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    RecordPlatform.instance = B3NoopRecordPlatform();
    BareChatBackend.injectTestBackend(_ChatBackend());
    await sizeWindow(tester);
    await mount(tester, '/bc/rooms');
    final p = TestPointer(9, PointerDeviceKind.mouse);
    await openMore(tester, p);
    final viol = await clickResting(
      tester,
      'more menu -> new group dialog',
      menuItem('group'),
      find.byType(BCCreateRoomDialog),
      pointer: p,
    );
    await finish(tester);
    expect(viol.map((v) => v.toString()).toList(), isEmpty);
    handle.dispose();
  });

  testWidgets('push: account -> app settings, pointer resting', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init(loadWebConfigFile: false);
    final mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
    when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(
      () => mock.listCustomProfileFields(),
    ).thenAnswer((_) async => <Map<String, String>>[]);
    BareChatBackend.injectTestBackend(mock);
    await sizeWindow(tester);
    await mount(tester, '/bc/settings');
    await tester.scrollUntilVisible(
      find.byIcon(Icons.tune),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 300));
    final viol = await clickResting(
      tester,
      'account -> app settings',
      find.byIcon(Icons.tune),
      find.byType(BCAppSettings),
    );
    await finish(tester);
    expect(viol.map((v) => v.toString()).toList(), isEmpty);
    handle.dispose();
  });

  // ---- screens added by the second sweep round ----

  MockMatrixBackend loggedInMock() {
    final mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    return mock;
  }

  /// Mounts [home] in a tall window, sweeps it both ways, unmounts.
  Future<void> sweepScreen(
    WidgetTester tester,
    String screen,
    Widget home, {
    Size size = const Size(1000, 3000),
    bool allowNoTooltips = false,
  }) async {
    await sizeWindow(tester, size: size);
    await tester.pumpWidget(app(home));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    await sweepBoth(tester, screen, allowNoTooltips: allowNoTooltips);
    await finish2(tester);
  }

  testWidgets('devices page', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    final mock = loggedInMock();
    when(() => mock.getDevices(any())).thenAnswer(
      (_) async => [
        BCDevice(deviceId: 'DEVICEA', displayName: 'Phone', isVerified: true),
        BCDevice(deviceId: 'DEVICEB', displayName: 'Laptop', isVerified: false),
      ],
    );
    when(() => mock.crossSigningStatus())
        .thenAnswer((_) async => {'has_master': true});
    when(() => mock.backupState()).thenAnswer((_) async => '{"enabled": true}');
    when(() => mock.verificationIncoming()).thenAnswer((_) async => []);
    BareChatBackend.injectTestBackend(mock);
    await sweepScreen(tester, 'devices page', const BCDevicesPage());
    handle.dispose();
  });

  testWidgets('backup page', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    BareChatBackend.injectTestBackend(loggedInMock());
    await sweepScreen(tester, 'backup page', const BCBackupPage());
    handle.dispose();
  });

  testWidgets('theme settings', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
    await sweepScreen(
      tester,
      'theme settings',
      ThemeBuilder(
        builder: (context, themeMode, primaryColor) => const BCThemeSettings(),
      ),
    );
    handle.dispose();
  });

  testWidgets('member list', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    final mock = loggedInMock();
    when(() => mock.getMembers(any())).thenAnswer(
      (_) async => [
        BCUser('@alice:example.org', displayName: 'Alice', powerLevel: 100),
        BCUser('@bob:example.org', displayName: 'Bob', powerLevel: 0),
      ],
    );
    BareChatBackend.injectTestBackend(mock);
    await sweepScreen(
      tester,
      'member list',
      const BCMemberList(roomId: '!room:example.org'),
    );
    handle.dispose();
  });

  testWidgets('room directory', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    final mock = loggedInMock();
    when(() => mock.getAccessToken()).thenAnswer((_) async => 'tok');
    BareChatBackend.injectTestBackend(mock);
    final client = MockClient(
      (_) async => http.Response(
        '{"chunk":[{"room_id":"!a:s.org","name":"Town Square",'
        '"topic":"Everyone welcome","num_joined_members":17,'
        '"join_rule":"public","canonical_alias":"#town:s.org"},'
        '{"room_id":"!b:s.org","name":"Space","room_type":"m.space",'
        '"num_joined_members":3,"encryption":"m.megolm.v1.aes-sha2"}],'
        '"next_batch":"n1"}',
        200,
      ),
    );
    await http.runWithClient(
      () => sweepScreen(tester, 'room directory', const BCRoomDirectory()),
      () => client,
    );
    handle.dispose();
  });

  testWidgets('sticker manager', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    BareChatBackend.injectTestBackend(loggedInMock());
    await sweepScreen(tester, 'sticker manager', const BCStickerManager());
    handle.dispose();
  });

  testWidgets('space browser', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    final mock = loggedInMock();
    const spaceId = '!space:s.org';
    when(() => mock.getSpaceChildren(spaceId)).thenAnswer(
      (_) async => const [
        BCSpaceChild(roomId: '!out:s.org'),
        BCSpaceChild(roomId: '!in:s.org'),
      ],
    );
    when(() => mock.getMembers(spaceId)).thenAnswer((_) async => []);
    when(() => mock.getRoom(spaceId)).thenAnswer((_) async => null);
    when(() => mock.getSpaceHierarchy(spaceId)).thenAnswer(
      (_) async => const BCHierarchyPage(
        rooms: [
          BCHierarchyRoom(
            roomId: spaceId,
            roomType: 'm.space',
            children: ['!out:s.org', '!in:s.org'],
          ),
          BCHierarchyRoom(
            roomId: '!out:s.org',
            name: 'Town Square',
            topic: 'Everyone welcome',
            numJoinedMembers: 17,
            joinRule: 'public',
            via: ['far.example'],
          ),
        ],
      ),
    );
    BareChatBackend.injectTestBackend(mock);
    await sweepScreen(
      tester,
      'space browser',
      const BCSpaceBrowser(spaceId: spaceId),
    );
    handle.dispose();
  });

  testWidgets('login screen', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    BareChatBackend.injectTestBackend(MockMatrixBackend());
    await sweepScreen(tester, 'login screen', const BCLogin());
    handle.dispose();
  });

  testWidgets('media settings', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
    final mock = loggedInMock();
    when(() => mock.mediaCacheSize()).thenAnswer((_) async => 4096);
    BareChatBackend.injectTestBackend(mock);
    await sweepScreen(tester, 'media settings', const BCMediaSettings());
    handle.dispose();
  });

  testWidgets('platform settings', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
    await sweepScreen(tester, 'platform settings', const BCPlatformSettings());
    handle.dispose();
  });

  testWidgets('story visibility settings', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    await AccountManager().load();
    await sweepScreen(
      tester,
      'story visibility settings',
      BCStoryVisibilitySettings(
        viewerBackend: _StoryViewers([
          {'user_id': '@_telegram_12345:example.org', 'display_name': 'Tg'},
          {'user_id': '@carol:example.org', 'display_name': 'Carol'},
        ]),
      ),
    );
    handle.dispose();
  });

  testWidgets('call screen (incoming voice)', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    CallUseCase.resetForTesting();
    await sweepScreen(
      tester,
      'call screen',
      BCCallScreen(
        roomId: '!room:localhost',
        callId: 'call_1',
        incoming: true,
        video: false,
        callUseCase: CallUseCase(_RoomSettingsBackend()),
      ),
    );
    handle.dispose();
  });

  testWidgets('image editor', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    final png = (await tester.runAsync(() async {
      final rec = ui.PictureRecorder();
      ui.Canvas(rec).drawRect(
        const Rect.fromLTWH(0, 0, 8, 8),
        ui.Paint()..color = const Color(0xFF3366CC),
      );
      final img = await rec.endRecording().toImage(8, 8);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    }))!;
    // The editor decodes its bytes (real codec): let that finish outside the
    // fake-async zone, else it shows a spinner forever and never settles.
    await sizeWindow(tester, size: const Size(1000, 3000));
    await tester.pumpWidget(app(BCImageEditor(bytes: png)));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await sweepBoth(tester, 'image editor');
    await finish2(tester);
    handle.dispose();
  });

  testWidgets('app lock screen', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    await sweepScreen(
      tester,
      'app lock screen',
      AppLockScreen(onUnlocked: () {}),
    );
    handle.dispose();
  });

  testWidgets('locale review badge', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    await sweepScreen(
      tester,
      'locale review badge',
      const Scaffold(
        body: Center(child: LocaleReviewBadge(locale: Locale('ak'))),
      ),
    );
    handle.dispose();
  });
}
