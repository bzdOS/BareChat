// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MISC-008 (FC #1647, "Switch account cause null value problem"): the
// account-switch UI (lib/barechat/ui/chat_list.dart's account-switch sheet,
// lib/barechat/ui/user_settings.dart's `_switchAccount`) used to call
// `AccountManager.switchTo` with no error handling at all — a failure
// partway through (the old backend is disposed before the new account's own
// init even runs, so a genuine failure there can leave the app looking
// logged-out/null mid-transition) became either a raw unhandled Future
// rejection (chat_list.dart's bare `.then(...)`, no `catchError`) or an
// exception that skipped straight past the method's own success snackbar
// with nothing shown at all (user_settings.dart's un-guarded `await`).
//
// chat_list.dart's fix routes a failed switchTo through
// `.catchError((e) => showError(e, label: ...))`, then always
// `.whenComplete(() => _refresh())` so the chat list reflects whatever the
// backend actually ended up in either way. This drives that exact
// catchError/whenComplete/showError shape through a minimal host widget —
// `ErrorHandler.showError` (lib/barechat/ui/utils.dart) is long-shipped,
// widely used infrastructure (room_settings.dart, devices_page.dart, and
// now chat_list.dart's account-switch handler) with no direct test of its
// own anywhere in this suite before this pass (grepped test/barechat/ for
// "showError"/"ErrorHandler" — zero hits).
import 'package:barechat/barechat/ui/utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Host extends StatefulWidget {
  const _Host({super.key});
  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> with ErrorHandler<_Host> {
  bool refreshed = false;

  /// Same shape as chat_list.dart's account-switch onTap: a Future that
  /// may fail, routed through catchError(showError)/whenComplete(refresh).
  void runSwitch(Future<void> Function() switchTo) {
    switchTo()
        .catchError((Object e) {
          showError(e, label: 'Could not switch account');
        })
        .whenComplete(() {
          if (mounted) setState(() => refreshed = true);
        });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      children: [
        ElevatedButton(
          onPressed: () => runSwitch(() async {}),
          child: const Text('ok'),
        ),
        ElevatedButton(
          onPressed: () => runSwitch(() async => throw Exception('boom')),
          child: const Text('fail'),
        ),
      ],
    ),
  );
}

void main() {
  testWidgets('a successful switch shows no snackbar and still refreshes', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: _Host()));

    await tester.tap(find.text('ok'));
    await tester.pump();
    await tester.pump();

    expect(find.byType(SnackBar), findsNothing);
    final state = tester.state<_HostState>(find.byType(_Host));
    expect(state.refreshed, isTrue);
  });

  testWidgets('a failed switch shows a labeled snackbar with the error, '
      'and still refreshes afterward (not left frozen on failure)', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: _Host()));

    await tester.tap(find.text('fail'));
    await tester.pump();
    await tester.pump();

    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.textContaining('Could not switch account'), findsOneWidget);
    expect(
      find.textContaining('boom'),
      findsOneWidget,
      reason:
          'the underlying exception text should still be visible, not just the label',
    );

    final state = tester.state<_HostState>(find.byType(_Host));
    expect(
      state.refreshed,
      isTrue,
      reason:
          'whenComplete must still run on failure — chat_list.dart\'s '
          '_refresh() should not be skipped just because switchTo failed',
    );
  });
}
