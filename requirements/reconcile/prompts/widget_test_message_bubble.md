<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# Sub-agent prompt: widget test for message rendering

You are writing a widget test for the BareChat Flutter project.

## Reconcile-prompt §7f gate (MUST follow)

1. Every test MUST have at least one `expect(...)` that names the SPECIFIC thing the clause promises. `expect(x, isNotNull)` NEVER qualifies.
2. No TAUTOLOGY: the expectation must NOT be produced by calling the thing under test.
3. No VACUOUS: every test body must contain at least one `expect(`.
4. Cap: max 3 new tests per requirement.
5. Place `// covers: REQ-XXXX-XXX` on the line ABOVE the test declaration.

## Pattern for message_bubble_test.dart

The file has a `bubbleOf(BCEvent e, {...})` helper that builds a `BCMessageBubble`.
Events are created with `event('id', body: 'text', msgType: 'm.text')`.

```dart
  // covers: REQ-XXXX-XXX
  testWidgets('description of what is tested (REQ-XXXX-XXX)', (tester) async {
    await tester.pumpWidget(bubbleOf(event('1', body: 'test content')));
    expect(find.textContaining('test content'), findsOneWidget);
  });
```

## Important notes

- Use `testWidgets` not `test` for widget tests.
- The `event()` function creates a `BCEvent`.
- `bubbleOf()` wraps the bubble in MaterialApp+Scaffold for testing.
- Use `find.textContaining()` or `find.byType()` for assertions.
