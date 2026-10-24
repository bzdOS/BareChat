// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// a11y-fix regression lock for the login screen's UI/UX debt fixes.
//
// scripts/check_ui_snapshot.py is the real gate, but it needs a live display
// capture and therefore cannot run on this host (see the capture attempt in
// the 2026-09-03 hub journal). These widget tests lock the individual fixes
// the snapshot pass found, so the next capture can only be BETTER than the
// recorded 16-finding baseline, never silently worse:
//
// * the show/hide-password button is findable by LABEL (was: unnamed except
//   for a tooltip — announced but not addressable),
// * the four TextButtons the snapshot measured at 40dp and the quick-server
//   rows it measured at 36dp (chips before login-chips) are at least Material's
//   48dp,
// * the "Stay signed in" control is a single labeled actionable node (was: an
//   unlabeled 40x40 checkbox),
// * the hint lines removed as copy-restating-itself stay gone.
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpLogin(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
    // Same logical surface the ledger's next capture will be taken at.
    tester.view.physicalSize = const Size(1280, 800);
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

  testWidgets('password field is addressable but value-only hidden', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpLogin(tester);
    // The wrapper contract (REQ-SEC-PWD-001 as narrowed by the a11y-fix
    // follow-up): the field's VALUE never appears in the semantics tree, but
    // the field itself stays findable — its own node carries the label, the
    // isTextField flag and a tap action, and is NOT hidden. (The original
    // REQ-SEC-PWD-001 build used Semantics(excludeSemantics: true) with no
    // own node, which the engine rendered as a fully hidden subtree: the
    // field was announced as NOTHING and the show/hide toggle inside it
    // vanished from the tree with it.)
    const secret = 'hunter2-secret-value';
    await tester.enterText(
      find.byKey(const ValueKey('login_password_field')),
      secret,
    );
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('login_password_field'));
    expect(field, findsOneWidget);
    final node = tester.getSemantics(field);
    final data = node.getSemanticsData();
    expect(
      data.flagsCollection.isHidden,
      isFalse,
      reason: 'value-only hiding: the field node itself must stay visible',
    );
    expect(
      data.actions & SemanticsAction.tap.index,
      isNonZero,
      reason:
          'with the child excluded the field loses its own tap action; '
          'the wrapper forwards the semantic tap to the focus node',
    );
    expect(
      data.label,
      contains('Password'),
      reason:
          'the field is announced by its label — the value is not the '
          'only thing a screen reader gets',
    );
    // The wrapper node (the only node the field's subtree still produces)
    // carries no trace of the typed value.
    expect(data.value, isNot(contains(secret)));
    expect(data.label, isNot(contains(secret)));
    // ...and neither does the show/hide toggle node next to it.
    final toggleData = tester
        .getSemantics(find.bySemanticsLabel('Show/hide password'))
        .getSemanticsData();
    expect(toggleData.value, isNot(contains(secret)));
    expect(toggleData.label, isNot(contains(secret)));
    semantics.dispose();
  });

  testWidgets('password field node mirrors focus into and out of the field', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpLogin(tester);
    final field = find.byKey(const ValueKey('login_password_field'));
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    expect(
      tester
          .getSemantics(field)
          .getSemanticsData()
          .hasFlag(SemanticsFlag.isFocused),
      isFalse,
      reason: 'nothing has been focused yet',
    );
    // Move focus the way a tap does - the way the platform tree learns about
    // it - WITHOUT any rebuild of the surrounding screen. A tap on a device
    // changes only the FocusNode, so this is exactly the state a
    // `uiautomator dump` taken right after the tap sees.
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(
      tester
          .getSemantics(field)
          .getSemanticsData()
          .hasFlag(SemanticsFlag.isFocused),
      isTrue,
      reason:
          'the field node is the only node the password field produces, '
          'so it is the only place focus can be reported - if it does not '
          'follow the FocusNode, neither a screen reader nor automation can '
          'tell which field is being typed into',
    );
    // ...and back out again, so the flag is not a one-way latch.
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(
      tester
          .getSemantics(field)
          .getSemanticsData()
          .hasFlag(SemanticsFlag.isFocused),
      isFalse,
      reason: 'losing focus must clear the flag too',
    );
    semantics.dispose();
  });

  testWidgets('password field accepts a semantic setText and still hides it', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpLogin(tester);
    final field = find.byKey(const ValueKey('login_password_field'));
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    final node = tester.getSemantics(field);
    // The node this field produces is the ONLY one it produces (the child's
    // own node is excluded to keep the value out of the tree), so if the node
    // cannot accept text, nothing can type into this field through the
    // platform tree: uiautomator, a screen reader and devctl.py set-text all
    // deliver new text through this one action.
    expect(
      node.getSemanticsData().hasAction(SemanticsAction.setText),
      isTrue,
      reason:
          'a text field node that cannot be set is a node automation has '
          'to drive blind - it looks like a field and refuses input',
    );
    // It must actually reach the field, not just advertise the action.
    tester.binding.pipelineOwner.semanticsOwner!.performAction(
      node.id,
      SemanticsAction.setText,
      'written-by-settext',
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).last)
          .controller!
          .text,
      'written-by-settext',
      reason: 'the action has to reach the field the way typing does',
    );
    // ...and the value must still not be readable back out of the tree. That
    // is the whole point of the wrapper, and a set path is exactly where it
    // would leak.
    expect(
      tester.getSemantics(field).getSemanticsData().value,
      isEmpty,
      reason:
          'a value written through semantics must not be readable back '
          'through semantics',
    );
    semantics.dispose();
  });

  testWidgets('show/hide-password toggle is findable by label', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpLogin(tester);
    // a11y-fix ledger finding, restored by moving the toggle OUT of the
    // value-hidden field subtree (Stack overlay): the button is reachable by
    // its Semantics label and actually toggles the obscuring.
    final toggle = find.bySemanticsLabel('Show/hide password');
    expect(toggle, findsOneWidget);
    expect(find.byIcon(Icons.visibility_outlined), findsOneWidget);
    // At the 1280x800 ledger geometry the password section is below the
    // fold (a11y-fix: the field sat at y≈956 in the old capture).
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);
    semantics.dispose();
  });

  // The quick-server list is collapsed by default so the login form fits a
  // phone screen; tests that measure what is INSIDE it open it first.
  Future<void> openQuickServers(WidgetTester tester) async {
    final trigger = find.widgetWithText(TextButton, 'Quick servers');
    expect(trigger, findsOneWidget);
    await tester.ensureVisible(trigger);
    await tester.pumpAndSettle();
    await tester.tap(trigger);
    await tester.pumpAndSettle();
  }

  testWidgets('quick-server rows meet the 48dp tap target', (tester) async {
    await pumpLogin(tester);
    await openQuickServers(tester);
    // login-chips: the quick servers are full-width 48dp InkWell rows now
    // (previously ActionChips), so this locks the measured minimum on each
    // row's own InkWell rather than a particular widget type.
    const servers = [
      'matrix-client.matrix.org',
      'matrix.org',
      'envs.net',
      'mozilla.org',
      'one.ems.host',
    ];
    var checked = 0;
    for (final server in servers) {
      final label = find.text(server);
      if (label.evaluate().isEmpty) {
        continue; // built lazily below the fold at this surface size
      }
      final row = find.ancestor(of: label, matching: find.byType(InkWell));
      expect(row, findsWidgets, reason: server);
      expect(
        tester.getSize(row.first).height,
        greaterThanOrEqualTo(48),
        reason: server,
      );
      checked += 1;
    }
    expect(checked, greaterThanOrEqualTo(1));
  });

  testWidgets('login screen TextButtons meet the 48dp tap target', (
    tester,
  ) async {
    await pumpLogin(tester);
    await openQuickServers(tester);
    const labelled = [
      'Use a custom homeserver list',
      "What's a homeserver?",
      'Forgot password?',
      'No account? Register',
    ];
    for (final label in labelled) {
      final button = find.ancestor(
        of: find.text(label),
        matching: find.byType(TextButton),
      );
      expect(button, findsOneWidget, reason: label);
      expect(
        tester.getSize(button).height,
        greaterThanOrEqualTo(48),
        reason: label,
      );
    }
  });

  testWidgets('stay-signed-in checkbox is labeled and the row toggles', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpLogin(tester);
    // The defect (a11y-fix): CheckboxListTile's inner checkbox rendered as
    // an UNLABELED 40x40 actionable node. The replacement gives the checkbox
    // itself a semanticLabel — assert on the checkbox's own node, not the
    // merged row (MergeSemantics legitimately produces both).
    expect(find.bySemanticsLabel('Stay signed in'), findsWidgets);
    expect(find.byType(Checkbox), findsOneWidget);
    final checkboxSemantics = tester.getSemantics(find.byType(Checkbox));
    expect(checkboxSemantics.label, contains('Stay signed in'));
    // The whole row toggles, like the CheckboxListTile it replaced.
    // The compact form puts this row near the bottom edge of the viewport, so
    // scroll it into view first rather than tapping a blind coordinate.
    await tester.ensureVisible(find.text('Stay signed in'));
    await tester.pumpAndSettle();
    // The compact form puts this row near the bottom edge of the viewport, so
    // scroll it into view first rather than tapping a blind coordinate.
    await tester.ensureVisible(find.text('Stay signed in'));
    await tester.pumpAndSettle();
    // Assert that the tap TOGGLES the checkbox rather than that it ends up in a
    // particular state. This row starts from the product default, so a fixed
    // expectation passes even when the tap never reaches the row at all - which
    // is exactly what happened while the control sat below the fold: the tap
    // missed, the default stayed, and the test was green without testing
    // anything.
    final before = tester.widget<Checkbox>(find.byType(Checkbox)).value;
    await tester.tap(find.text('Stay signed in'));
    await tester.pumpAndSettle();
    final after = tester.widget<Checkbox>(find.byType(Checkbox)).value;
    expect(after, isNot(before), reason: 'the whole row toggles');
    semantics.dispose();
  });

  testWidgets('restating hint copy removed by the a11y-fix pass stays gone', (
    tester,
  ) async {
    await pumpLogin(tester);
    const removed = [
      'Your password is encrypted in transit.',
      'You can also sign in with SSO if your homeserver supports it.',
      'Your password stays on this device — use a password manager for convenience.',
      'Your password is never stored on this device.',
      'Sign in stores your session locally.',
      'Session tokens expire on logout.',
      'Your session is secure.',
      'Stay signed in keeps your session on this device.',
      'SSO opens a browser window.',
      'SSO keeps your password off this device.',
      'SSO bypasses the password.',
      'SSO sessions are managed by your server.',
      'SSO signs in through your server.',
    ];
    for (final line in removed) {
      expect(find.text(line), findsNothing, reason: line);
    }
    // The one line the earlier copy pass kept still renders once. The three it
    // used to keep alongside it (the Caps Lock warning, the session-token note
    // and the stay-signed-in note) were dropped by the later "one explanatory
    // line per screen" trim, so they are asserted gone with the rest.
    expect(find.text('Your homeserver verifies your login.'), findsOneWidget);
    for (final line in const [
      'Check that Caps Lock is off before signing in.',
      'Signing in stores a session token on this device.',
      'Stay signed in keeps your session so you don\'t re-login.',
    ]) {
      expect(find.text(line), findsNothing, reason: line);
    }
  });

  testWidgets('credential fields keep their 48dp minimum height', (
    tester,
  ) async {
    await pumpLogin(tester);
    // a11y-tap-target: the homeserver, username and password fields all carry
    // an explicit minHeight: 48 so the short-body branch never shrinks them
    // below Material's 48dp tap-target floor.
    for (final key in const [
      ValueKey('login_homeserver_field'),
      ValueKey('login_username_field'),
      ValueKey('login_password_field'),
    ]) {
      final field = find.byKey(key);
      expect(field, findsOneWidget, reason: key.toString());
      expect(
        tester.getSize(field).height,
        greaterThanOrEqualTo(48),
        reason: key.toString(),
      );
    }
  });

  testWidgets('rarely-needed sign-in paths collapse behind Advanced', (
    tester,
  ) async {
    await pumpLogin(tester);
    // ux-login: SSO, access token and session-file sign-in were eight of
    // nine equal-weight paths down one scroll. Collapsed by default — and
    // gone from the tree entirely, not merely invisible.
    expect(find.text('Advanced sign-in options'), findsOneWidget);
    expect(find.text('Sign in with an access token'), findsNothing);
    expect(find.text('Import session file'), findsNothing);
    expect(find.byIcon(Icons.expand_more), findsOneWidget);

    // The disclosure sits below the fold at 1280x800 — scroll to it first.
    await tester.ensureVisible(find.text('Advanced sign-in options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Advanced sign-in options'));
    await tester.pumpAndSettle();
    expect(find.text('Sign in with an access token'), findsOneWidget);
    expect(find.text('Import session file'), findsOneWidget);
    expect(
      find.text('SSO opens in your browser to authenticate.'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.expand_less), findsOneWidget);
    // The primary credential path never moved.
    expect(find.byKey(const ValueKey('login_sign_in_button')), findsOneWidget);
  });

  testWidgets('import-session button meets the 48dp tap target', (
    tester,
  ) async {
    await pumpLogin(tester);
    await openQuickServers(tester);
    await tester.ensureVisible(find.text('Advanced sign-in options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Advanced sign-in options'));
    await tester.pumpAndSettle();
    // a11y-fix: TextButton.icon renders at 64x40 by default; the explicit
    // minimumSize: Size(64, 48) lifts it to the 48dp floor.
    final button = find.widgetWithText(TextButton, 'Import session file');
    expect(button, findsOneWidget);
    expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
  });

}
