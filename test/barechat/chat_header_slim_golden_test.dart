// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Golden capture of the slimmed chat header (task 468).
// Captures the AppBar/header area at 1280x800 (desktop) and 360x800 (phone).
// Uses a minimal AppBar setup to avoid plugin initialization issues.

import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting();
  });

  testWidgets('golden: slim header at desktop 1280x800', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          appBar: AppBar(
            leading: IconButton(
              icon: const BCIcon(BCIcons.arrowL),
              onPressed: () {},
              tooltip: 'Back to rooms',
            ),
            title: const Text('Room Name'),
            actions: [
              IconButton(
                icon: const BCIcon(BCIcons.search),
                onPressed: () {},
                tooltip: 'Search messages (Ctrl+F)',
              ),
              IconButton(
                icon: const BCIcon(BCIcons.handset),
                onPressed: () {},
                tooltip: 'Voice call',
              ),
              PopupMenuButton<String>(
                icon: const BCIcon(BCIcons.moreV),
                tooltip: 'Room options',
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'toggle_favourite',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.star),
                      title: const Text('Add to favourites'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'toggle_header',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.unfoldLess),
                      title: const Text('Collapse header'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'select_messages',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.checklist),
                      title: const Text('Select messages'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'video_call',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.video),
                      title: const Text('Video call'),
                    ),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'copy_room_name',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.copy),
                      title: const Text('Copy room name'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'copy_room_link',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.link),
                      title: const Text('Copy room link'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'copy_user_id',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.user),
                      title: const Text('Copy my user ID'),
                    ),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'room_settings',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.gear),
                      title: const Text('Room settings'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'shortcuts',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.keyboard),
                      title: const Text('Shortcuts'),
                      subtitle: const Text('Ctrl+Shift+?'),
                    ),
                  ),
                ],
              ),
            ],
          ),
          body: const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(AppBar),
      matchesGoldenFile(
        'goldens/chat_header_slim_desktop_1280x800.png',
      ),
    );
  });

  testWidgets('golden: slim header at phone 360x800', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          appBar: AppBar(
            leading: IconButton(
              icon: const BCIcon(BCIcons.arrowL),
              onPressed: () {},
              tooltip: 'Back to rooms',
            ),
            title: const Text('Room Name'),
            actions: [
              IconButton(
                icon: const BCIcon(BCIcons.search),
                onPressed: () {},
                tooltip: 'Search messages (Ctrl+F)',
              ),
              IconButton(
                icon: const BCIcon(BCIcons.handset),
                onPressed: () {},
                tooltip: 'Voice call',
              ),
              PopupMenuButton<String>(
                icon: const BCIcon(BCIcons.moreV),
                tooltip: 'Room options',
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'toggle_favourite',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.star),
                      title: const Text('Add to favourites'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'toggle_header',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.unfoldLess),
                      title: const Text('Collapse header'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'select_messages',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.checklist),
                      title: const Text('Select messages'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'video_call',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.video),
                      title: const Text('Video call'),
                    ),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'copy_room_name',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.copy),
                      title: const Text('Copy room name'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'copy_room_link',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.link),
                      title: const Text('Copy room link'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'copy_user_id',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.user),
                      title: const Text('Copy my user ID'),
                    ),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'room_settings',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.gear),
                      title: const Text('Room settings'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'shortcuts',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.keyboard),
                      title: const Text('Shortcuts'),
                      subtitle: const Text('Ctrl+Shift+?'),
                    ),
                  ),
                ],
              ),
            ],
          ),
          body: const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(AppBar),
      matchesGoldenFile(
        'goldens/chat_header_slim_phone_360x800.png',
      ),
    );
  });
}
