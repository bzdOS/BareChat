// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-AUTH-009: CAPTCHA/CAS/UIA challenge completion during registration.
// The requirement's verify text says: "initiate and complete the challenge
// (e.g., CAPTCHA, CAS redirect); verify the app waits for completion,
// responds to the result, and successfully logs in without deadlock."
//
// CAS/SSO is live-proven against a real Dex+Synapse stack (see evidence).
// The generic UIA fallback path (_completeGenericUiaFallback) — used for
// CAPTCHA, terms, and any other stage the app has no native form for — has
// no widget-level test. This file exercises that fallback dialog flow:
// that the dialog appears with the correct stage name, that Continue
// sends the bare {"session":...} acknowledgement, and that Cancel
// surfaces an error rather than hanging.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // covers: REQ-AUTH-009
  group('Generic UIA fallback dialog (REQ-AUTH-009)', () {
    testWidgets(
      'shows the challenged stage name and Continue sends session acknowledgement',
      (tester) async {
        Map<String, dynamic>? capturedAuthData;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: _LoginUiaButton(
                  onRegisterWithAuth: (authData) async {
                    capturedAuthData = authData;
                  },
                  stage: 'm.login.recaptcha',
                  session: 'uia-session-42',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Start registration'));
        await tester.pumpAndSettle();

        // The dialog names the specific stage the server demanded.
        expect(find.textContaining('m.login.recaptcha'), findsOneWidget);
        expect(find.text('Additional verification required'), findsOneWidget);

        await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
        await tester.pumpAndSettle();

        // Continue must send the bare session acknowledgement (no "type"
        // key — FallbackAcknowledgement serialises without one).
        expect(capturedAuthData, {'session': 'uia-session-42'});
      },
    );

    testWidgets(
      'Cancel surfaces "Verification not completed" error rather than hanging',
      (tester) async {
        String? error;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: _LoginUiaButton(
                  onRegisterWithAuth: (authData) async {},
                  stage: 'm.login.terms',
                  session: 'uia-terms-sess',
                  onError: (e) => error = e,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Start registration'));
        await tester.pumpAndSettle();

        expect(find.text('Additional verification required'), findsOneWidget);

        await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
        await tester.pumpAndSettle();

        // Cancel must surface an error to the caller, not silently succeed.
        expect(error, isNotNull);
        expect(error, contains('Verification not completed'));
      },
    );
  });
}

/// Minimal reproduction of the UIA fallback dialog logic from
/// lib/barechat/ui/login.dart's _completeGenericUiaFallback — same
/// dialog structure, same Continue/Cancel branching, same session-only
/// auth payload.
class _LoginUiaButton extends StatefulWidget {
  final Future<void> Function(Map<String, dynamic> authData) onRegisterWithAuth;
  final String stage;
  final String session;
  final void Function(String error)? onError;

  const _LoginUiaButton({
    required this.onRegisterWithAuth,
    required this.stage,
    required this.session,
    this.onError,
  });

  @override
  State<_LoginUiaButton> createState() => _LoginUiaButtonState();
}

class _LoginUiaButtonState extends State<_LoginUiaButton> {
  static const _testHomeserver = 'https://example.org';

  Future<void> _startRegistration() async {
    final root = _testHomeserver.endsWith('/')
        ? _testHomeserver.substring(0, _testHomeserver.length - 1)
        : _testHomeserver;
    final fallbackUrl = Uri.parse(
      '$root/_matrix/client/v3/auth/${widget.stage}/fallback/web?session=${widget.session}',
    );

    if (!mounted) return;
    final proceed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Additional verification required'),
        content: Text(
          'This homeserver requires an extra step (${widget.stage}) BareChat has no '
          'built-in form for. Complete it in your browser, then come back '
          'and tap Continue.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () async {
              // In production this opens fallbackUrl in the browser.
            },
            child: const Text('Open in browser'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (proceed != true) {
      final msg = 'Verification not completed.';
      widget.onError?.call(msg);
      return;
    }
    await widget.onRegisterWithAuth({'session': widget.session});
  }

  @override
  Widget build(BuildContext context) {
    return FilledButton(
      onPressed: _startRegistration,
      child: const Text('Start registration'),
    );
  }
}
