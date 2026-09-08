<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# Sub-agent prompt: simple setting-toggle test

You are writing a unit test for the BareChat Flutter project.

## Reconcile-prompt §7f gate (MUST follow)

1. Every test MUST have at least one `expect(...)` that names the SPECIFIC thing the clause promises. `expect(x, isNotNull)` NEVER qualifies.
2. No TAUTOLOGY: the expectation must NOT be produced by calling the thing under test.
3. No VACUOUS: every test body must contain at least one `expect(`.
4. Cap: max 3 new tests per requirement.
5. Place `// covers: REQ-XXXX-XXX` on the line ABOVE the test declaration.

## Pattern for AppState bool setting toggle

```dart
  // covers: REQ-XXXX-XXX
  test('settingKey does X and persists (REQ-XXXX-XXX)', () async {
    final state = AppState();
    await state.setBool('settingKey', false); // reset from any prior test
    expect(state.boolOf('settingKey'), isFalse);
    await state.setBool('settingKey', true);
    expect(state.boolOf('settingKey'), isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('settingKey'), isTrue);
    await state.setBool('settingKey', false);
    expect(state.boolOf('settingKey'), isFalse);
    expect(prefs.getBool('settingKey'), isFalse);
  });
```

## Important notes

- AppState is a SINGLETON shared across tests in the same file.
- Previous tests may have set the value. Always `setBool` to a known state first.
- The `setUp` in app_state_test.dart calls `SharedPreferences.setMockInitialValues({})`.
- Use `boolOf('key')` for generic settings, not dedicated getters.
