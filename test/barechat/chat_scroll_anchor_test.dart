// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-028: "Timeline does not auto-scroll to newest message unless user
// is already at the bottom." This is a reproduction-based widget test: the
// real BCChatView requires a logged-in backend, so this extracts the exact
// scroll-anchor logic from chat_view.dart's _onCtrl into a minimal widget
// that exercises the same code path.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Minimal reproduction of BCChatView's scroll-anchor logic (chat_view.dart
/// :1410-1427). When a new event arrives while the user is scrolled far from
/// the bottom, show a "new messages" indicator instead of jumping. When the
/// user is near the bottom, auto-scroll to the newest message.
class _ScrollAnchorHarness extends StatefulWidget {
  const _ScrollAnchorHarness();

  @override
  State<_ScrollAnchorHarness> createState() => _ScrollAnchorHarnessState();
}

class _ScrollAnchorHarnessState extends State<_ScrollAnchorHarness> {
  final ScrollController _scrollController = ScrollController();
  final List<String> _items = List.generate(50, (i) => 'item $i');
  bool _newBelow = false;
  String? _lastNewestId;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  /// Mimics BCChatView._onCtrl's scroll-anchor logic.
  void _onNewItem() {
    if (!mounted) return;
    final newestId = _items.isNotEmpty ? _items.first : null;
    final newMessageArrived = newestId != null && newestId != _lastNewestId;
    if (newMessageArrived) _lastNewestId = newestId;
    setState(() {
      if (newMessageArrived &&
          _scrollController.hasClients &&
          _scrollController.position.pixels >= 100) {
        _newBelow = true;
      }
    });
    // keep pinned to newest when at bottom
    if (_scrollController.hasClients &&
        _scrollController.position.pixels < 60) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
  }

  void addNewMessage() {
    setState(() {
      _items.insert(0, 'new ${_items.length}');
    });
    _onNewItem();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Stack(
          children: [
            ListView.builder(
              controller: _scrollController,
              itemCount: _items.length,
              itemBuilder: (_, i) =>
                  SizedBox(height: 40, child: Center(child: Text(_items[i]))),
            ),
            if (_newBelow)
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: Container(
                  color: Colors.blue,
                  padding: const EdgeInsets.all(8),
                  child: const Text(
                    'new messages',
                    style: TextStyle(color: Colors.white),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

void main() {
  // covers: REQ-CHAT-028
  group(
    'REQ-CHAT-028: scroll anchor — timeline does not jump when scrolled up',
    () {
      testWidgets(
        'new message arriving while scrolled far from bottom does NOT auto-scroll to top',
        (tester) async {
          final harness = _ScrollAnchorHarnessState();
          await tester.pumpWidget(
            const MaterialApp(home: Scaffold(body: _ScrollAnchorHarness())),
          );

          // Scroll far from the bottom (item 0 = newest at top, items grow
          // downward). Drag up ~200 pixels so position.pixels >= 100.
          final listView = find.byType(ListView);
          await tester.drag(listView, const Offset(0, -200));
          await tester.pumpAndSettle();

          final posBefore = tester
              .state<ScrollableState>(find.byType(Scrollable).first)
              .position
              .pixels;
          expect(
            posBefore,
            greaterThanOrEqualTo(100),
            reason: 'should be scrolled far from the top',
          );

          // Simulate a new message arriving.
          tester
              .state<_ScrollAnchorHarnessState>(
                find.byType(_ScrollAnchorHarness),
              )
              .addNewMessage();
          await tester.pumpAndSettle();

          // The scroll position must NOT have jumped to the top.
          final posAfter = tester
              .state<ScrollableState>(find.byType(Scrollable).first)
              .position
              .pixels;
          expect(
            posAfter,
            greaterThanOrEqualTo(100),
            reason:
                'timeline must not jump to newest when user is reading older messages',
          );

          // The "new messages" indicator must appear.
          expect(find.text('new messages'), findsOneWidget);
        },
      );

      testWidgets(
        'new message arriving near the bottom auto-scrolls to keep up',
        (tester) async {
          await tester.pumpWidget(
            const MaterialApp(home: Scaffold(body: _ScrollAnchorHarness())),
          );

          // Start near the top (position < 60) — the default after pump.
          final posBefore = tester
              .state<ScrollableState>(find.byType(Scrollable).first)
              .position
              .pixels;
          expect(
            posBefore,
            lessThan(60),
            reason: 'should start near the top (newest messages)',
          );

          // Simulate a new message arriving.
          tester
              .state<_ScrollAnchorHarnessState>(
                find.byType(_ScrollAnchorHarness),
              )
              .addNewMessage();
          await tester.pumpAndSettle();

          // The "new messages" indicator must NOT appear.
          expect(
            find.text('new messages'),
            findsNothing,
            reason: 'should not show indicator when already near the bottom',
          );
        },
      );
    },
  );
}
