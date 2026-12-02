// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/ui/utils.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

List<TextSpan> _spans(String html) => parseHtmlToStyled(
  html,
  const TextStyle(fontSize: 13),
).whereType<TextSpan>().toList();

String _text(List<TextSpan> s) => s.map((e) => e.text ?? '').join();

void main() {
  testWidgets('HTML notice renders bold text in a RichText', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RichText(
            text: TextSpan(
              children: parseHtmlToStyled(
                '<b>Build failed</b> on main',
                const TextStyle(fontSize: 13),
              ),
            ),
          ),
        ),
      ),
    );
    final rt = tester.widget<RichText>(find.byType(RichText).last);
    final spans = (rt.text as TextSpan).children!.cast<TextSpan>();
    final bold = spans.firstWhere((s) => s.text == 'Build failed');
    expect(bold.style!.fontWeight, FontWeight.w700);
  });

  test('javascript: link is not tappable, https link is', () {
    final bad = _spans('<a href="javascript:alert(1)">x</a>');
    expect(bad.single.recognizer, isNull);
    expect(bad.single.style!.decoration, isNot(TextDecoration.underline));
    final data = _spans('<a href="data:text/html,hi">x</a>');
    expect(data.single.recognizer, isNull);
    for (final u in [
      'https://a.b/',
      'http://a.b',
      'mailto:a@b.c',
      'matrix:r/x',
    ]) {
      final ok = _spans('<a href="$u">x</a>');
      expect(ok.single.recognizer, isA<TapGestureRecognizer>(), reason: u);
    }
  });

  test('numeric and named entities are decoded', () {
    expect(_text(_spans('a &#65;&#x42; &amp;lt; &lt;')), 'a AB &lt; <');
  });

  test('headings are bold, hr emits a rule, color tags apply color', () {
    final h = _spans('<h2>Title</h2>rest');
    expect(
      h.firstWhere((s) => s.text == 'Title').style!.fontWeight,
      FontWeight.w700,
    );
    expect(_text(_spans('a<hr>b')), contains('─'));
    final c = _spans(
      '<span data-mx-color="#ff0000">r</span><font color="#00ff00">g</font>',
    );
    expect(c[0].style!.color, const Color(0xFFFF0000));
    expect(c[1].style!.color, const Color(0xFF00FF00));
  });
}
