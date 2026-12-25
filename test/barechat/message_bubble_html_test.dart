// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests: formatted_body (org.matrix.custom.html) as rendered by
// BCMessageBubble: headings, hr, data-mx-color, numeric entities, link scheme
// allowlist, and <img> (only mxc:// becomes a picture).
import 'package:barechat/barechat/features/media_request.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

class _FakeUrlLauncher extends UrlLauncherPlatform {
  final List<String> launchCalls = [];

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> canLaunch(String url) async => true;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launchCalls.add(url);
    return true;
  }
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  Widget bubble(String formatted, {String msgType = 'm.notice'}) {
    final e = BCEvent(
      '1',
      formattedBody: formatted,
      senderId: '@alice:example.org',
      senderName: 'Alice',
      body: 'plain fallback',
      messageType: msgType,
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
    );
    return MaterialApp(
      home: Scaffold(
        body: BCMessageBubble(
          event: e,
          roomId: '!room:example.org',
          outgoing: false,
          canRedactOthers: false,
          reactions: const [],
          resolveMxc: (s) => s,
          isImage: false,
          encrypted: false,
          isPinned: false,
          ogDataList: const [],
          autoLoadImage: false,
          showCaptions: true,
          onReact: (_) {},
          onDelete: () {},
          threadReplyCount: 0,
        ),
      ),
    );
  }

  List<TextSpan> textSpans(WidgetTester tester, String containing) {
    final f = find.byWidgetPredicate(
      (w) => w is RichText && w.text.toPlainText().contains(containing),
    );
    expect(f, findsOneWidget);
    final out = <TextSpan>[];
    (tester.widget<RichText>(f).text as TextSpan).visitChildren((s) {
      if (s is TextSpan && s.text != null) out.add(s);
      return true;
    });
    return out;
  }

  double sizeOf(TextSpan s) => s.style?.fontSize ?? 14;

  testWidgets('h1-h6 render bold and larger than body text, h1 the largest', (
    tester,
  ) async {
    await tester.pumpWidget(
      bubble(
        '<h1>H1x</h1><h2>H2x</h2><h3>H3x</h3><h4>H4x</h4>'
        '<h5>H5x</h5><h6>H6x</h6>body text',
      ),
    );
    final spans = textSpans(tester, 'body text');
    final body = sizeOf(spans.firstWhere((s) => s.text == 'body text'));
    var prev = double.infinity;
    for (var n = 1; n <= 6; n++) {
      final h = spans.firstWhere((s) => s.text == 'H${n}x');
      expect(h.style!.fontWeight, FontWeight.w700, reason: 'h$n bold');
      expect(sizeOf(h), greaterThan(body), reason: 'h$n larger than body');
      expect(sizeOf(h), lessThan(prev), reason: 'h$n smaller than h${n - 1}');
      prev = sizeOf(h);
    }
  });

  testWidgets('hr renders a visible separator between blocks', (tester) async {
    await tester.pumpWidget(bubble('above<hr>below'));
    final text = textSpans(tester, 'above').map((s) => s.text).join();
    expect(text, contains('above\n────────\nbelow'));
  });

  testWidgets('data-mx-color colors the span text', (tester) async {
    await tester.pumpWidget(
      bubble('<span data-mx-color="#ff0000">red</span> plain'),
    );
    final spans = textSpans(tester, 'red');
    expect(
      spans.firstWhere((s) => s.text == 'red').style!.color,
      const Color(0xFFFF0000),
    );
    expect(
      spans.firstWhere((s) => s.text == ' plain').style!.color,
      isNot(const Color(0xFFFF0000)),
    );
  });

  testWidgets('numeric entities &#65; and &#x41; decode to A', (tester) async {
    await tester.pumpWidget(bubble('d&#65;&#x41;d'));
    expect(textSpans(tester, 'd').map((s) => s.text).join(), 'dAAd');
  });

  testWidgets('javascript: link is NOT tappable; https link next to it is', (
    tester,
  ) async {
    final fake = _FakeUrlLauncher();
    final prev = UrlLauncherPlatform.instance;
    UrlLauncherPlatform.instance = fake;
    addTearDown(() => UrlLauncherPlatform.instance = prev);
    await tester.pumpWidget(
      bubble(
        '<a href="javascript:alert(1)">badlink</a> '
        '<a href="https://example.org/ok">goodlink</a>',
      ),
    );
    final spans = textSpans(tester, 'badlink');
    final bad = spans.firstWhere((s) => s.text == 'badlink');
    final good = spans.firstWhere((s) => s.text == 'goodlink');
    expect(bad.recognizer, isNull);
    expect(good.recognizer, isA<TapGestureRecognizer>());
    (good.recognizer as TapGestureRecognizer).onTap!();
    await tester.pump();
    expect(fake.launchCalls, ['https://example.org/ok']);
  });

  testWidgets('img mxc:// draws a picture loaded from the mxc url', (
    tester,
  ) async {
    await tester.pumpWidget(
      bubble(
        'x<img src="mxc://h.example/abc" alt="cat" width="48" height="24">y',
      ),
    );
    final img = tester.widget<Image>(find.byType(Image));
    expect((img.image as MediaImage).url, 'mxc://h.example/abc');
    expect(img.width, 48);
    expect(img.height, 24);
  });

  testWidgets('img mxc:// size is capped, also in an m.text message', (
    tester,
  ) async {
    await tester.pumpWidget(
      bubble(
        '<img src="mxc://h.example/big" width="5000" height="9000">',
        msgType: 'm.text',
      ),
    );
    final img = tester.widget<Image>(find.byType(Image));
    expect(img.width, lessThanOrEqualTo(320));
    expect(img.height, lessThanOrEqualTo(320));
  });

  testWidgets('img with https/http/data/javascript src draws no picture', (
    tester,
  ) async {
    await tester.pumpWidget(
      bubble(
        '<img src="https://example.org/a.png" alt="A">'
        '<img src="http://example.org/b.png" alt="B">'
        '<img src="data:image/png;base64,AAAA" alt="C">'
        '<img src="javascript:alert(1)" alt="D"> tail',
      ),
    );
    expect(find.byType(Image), findsNothing);
    final text = textSpans(tester, 'tail').map((s) => s.text).join();
    expect(text, 'ABCD tail');
  });
}
