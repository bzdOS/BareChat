// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A phone's composer, reply and attachment buttons are 48 px targets, the send circle 38 inside one.

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/finders.g.dart';

void main() {
  testWidgets('phone targets are at least 48, the circle 38', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = TextEditingController(text: 'hi');
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: Column(
            children: [
              BCReplyBar(
                event: BCEvent('\$e', body: 'x', messageType: 'm.text'),
                onCancel: () {},
                label: 'Reply',
              ),
              BCPendingFilesBar(
                files: const [
                  BCPendingFileInfo(filename: 'a', size: 1, msgtype: 'm.file'),
                ],
                onRemove: (_) {},
              ),
              BCInputBar(
                controller: controller,
                focusNode: focus,
                onSend: () {},
                onPickMedia: () {},
                onEmoji: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final e in find.byType(IconButton).evaluate()) {
      final size = tester.getSize(find.byWidget(e.widget));
      expect(size.width >= 48 && size.height >= 48, isTrue, reason: '$size');
    }
    final circle = find.descendant(
      of: ChatFinders.chatSendButtonByKey,
      matching: find.byType(Material),
    );
    expect(tester.getSize(circle.first), const Size(38, 38));
    debugDefaultTargetPlatformOverride = null;
  });
}
