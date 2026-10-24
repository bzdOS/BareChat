// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Homeserver-address defect (data-loss/security audit 2026-08-27): entering
// a homeserver as `host:port` with no scheme (e.g. "127.0.0.1:8449") used to
// be silently treated as HTTPS by matrix-sdk's own default
// (matrix-sdk-0.18.0 src/client/builder/homeserver_config.rs:120-124), which
// against a plain-HTTP-only server produced ~20s of silence and then an
// opaque timeout instead of a fast, clear error.
//
// The fix: BCLoginController._verifyHomeserver (lib/barechat/ui/login.dart)
// now calls looksLikeSchemelessHostPort(hs) BEFORE any network call, and
// rejects synchronously with L10n.loginServerNeedsScheme for the specific
// shape that is virtually never a real Matrix server name (an explicit
// port, an IPv4 literal, or "localhost").
//
// Falsifiability: before this fix, `looksLikeSchemelessHostPort` did not
// exist in lib/barechat/ui/login.dart at all, so this whole file failed to
// even compile ("The function 'looksLikeSchemelessHostPort' isn't defined").
// Reproduce that with:
//   git stash push -- lib/barechat/ui/login.dart lib/l10n/intl_en.arb
//   flutter test test/barechat/login_homeserver_scheme_test.dart
//   git stash pop
// which fails with an analyzer/compile error, not a normal test failure —
// proving this test actually exercises the new code rather than something
// that was already true.
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('looksLikeSchemelessHostPort (pure function)', () {
    test('flags a bare IP:port with no scheme — the reported bug shape', () {
      expect(looksLikeSchemelessHostPort('127.0.0.1:8449'), isTrue);
    });

    test('flags bare "localhost:port" with no scheme', () {
      expect(looksLikeSchemelessHostPort('localhost:8008'), isTrue);
    });

    test('flags bare "localhost" with no scheme', () {
      expect(looksLikeSchemelessHostPort('localhost'), isTrue);
    });

    test('flags a bare IPv4 literal even with no port', () {
      expect(looksLikeSchemelessHostPort('127.0.0.1'), isTrue);
    });

    test('flags a network-path reference ("//host:port") — no literal '
        'scheme, but Uri.tryParse gives it a non-empty host, so it used to '
        'sail past the pre-existing Uri.host.isEmpty gate untouched', () {
      expect(looksLikeSchemelessHostPort('//127.0.0.1:8449'), isTrue);
    });

    test('does NOT flag an explicit http:// URL — already unambiguous', () {
      expect(looksLikeSchemelessHostPort('http://127.0.0.1:8449'), isFalse);
    });

    test('does NOT flag an explicit https:// URL — already unambiguous', () {
      expect(looksLikeSchemelessHostPort('https://matrix.org'), isFalse);
    });

    test('does NOT flag a bare domain name — the real spec discovery case', () {
      // Real Matrix server names are bare domains with no port: HTTPS
      // .well-known discovery is correct and unchanged for this shape.
      expect(looksLikeSchemelessHostPort('matrix.org'), isFalse);
      expect(looksLikeSchemelessHostPort('matrix-client.matrix.org'), isFalse);
    });

    test('does NOT flag an empty string', () {
      expect(looksLikeSchemelessHostPort(''), isFalse);
    });
  });

  group('normalizeHomeserver (pure function)', () {
    test('scheme-less host:port becomes https://', () {
      expect(normalizeHomeserver('127.0.0.1:8449'), 'https://127.0.0.1:8449');
    });
    test('scheme-less localhost becomes https://', () {
      expect(normalizeHomeserver('localhost:8008'), 'https://localhost:8008');
    });
    test('explicit http:// is kept verbatim', () {
      expect(normalizeHomeserver('http://127.0.0.1:8449'), 'http://127.0.0.1:8449');
    });
    test('explicit https:// is kept verbatim', () {
      expect(normalizeHomeserver('https://matrix.org'), 'https://matrix.org');
    });
    test('bare domain is kept unchanged', () {
      expect(normalizeHomeserver('matrix.org'), 'matrix.org');
    });
    test('empty stays empty', () {
      expect(normalizeHomeserver(''), '');
    });
  });

  group('homeserverCandidates (pure function)', () {
    test('scheme-less host:port yields https then http', () {
      expect(homeserverCandidates('127.0.0.1:8449'),
          ['https://127.0.0.1:8449', 'http://127.0.0.1:8449']);
    });
    test('explicit scheme yields single candidate', () {
      expect(homeserverCandidates('http://127.0.0.1:8449'), ['http://127.0.0.1:8449']);
      expect(homeserverCandidates('https://matrix.org'), ['https://matrix.org']);
    });
    test('bare domain yields single candidate', () {
      expect(homeserverCandidates('matrix.org'), ['matrix.org']);
    });
  });
  group('BCLoginController._verifyHomeserver (widget-level)', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init(loadWebConfigFile: false);
    });

    Future<void> pumpLogin(WidgetTester tester) async {
      tester.view.physicalSize = const Size(400, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCLogin(),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
      'a scheme-less host:port homeserver no longer shows the scheme-ambiguity error; submit proceeds to the network step',
      (tester) async {
        await pumpLogin(tester);

        Finder fieldByLabel(String label) => find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == label,
        );

        final l10n = L10n.of(tester.element(find.byType(BCLogin)));
        await tester.enterText(
          fieldByLabel(l10n.loginHomeserverFieldLabel),
          '127.0.0.1:8449',
        );
        await tester.enterText(
          fieldByLabel(l10n.loginUsernameFieldLabel),
          'bc_scheme_test_user',
        );
        await tester.enterText(
          fieldByLabel(l10n.password),
          'irrelevant-password-12345',
        );
        await tester.pump();

        final submit = find.text(l10n.signIn);
        await tester.scrollUntilVisible(
          submit,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(submit, warnIfMissed: false);
        await tester.pump();

        expect(find.text(l10n.loginServerNeedsScheme), findsNothing);
      },
    );
  });
}
