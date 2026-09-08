<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-023 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-THEME-023`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | On Android 12+, enable Material You; verify dynamic accent colors | DEVICE-TODO | DEVICE-DONE | Verified live on ***REMOVED*** (Android 16 / SDK 36 — comfortably Android 12+), build `ed1f9b2bb`+instrumentation, provenance checked first. The platform genuinely supplies a scheme (`dynamicColorAvailable: true`), and the app applies it rather than its own seed. Proven by *changing* the system palette and watching the app follow — see the device-pass section for the before/after table. |
| C2 | Test theme switching on app restart; confirm dynamic colors apply | DEVICE-TODO | DEVICE-DONE | Switched Light/Dark through the app's own Theme settings, then `am force-stop` + cold launch. The chosen mode survived the restart (`themeMode: light`, surface `fff9f9f9`) **and** dynamic colors were still applied afterwards: `appliedPrimary ff9c4140`, derived from the platform's `dynamicLightPrimary ff84504e`, versus `staticSeedLightPrimary ff6750a4` which is what a no-platform-input build would have used. |
## Test quality
| test | check | action |
|------|-------|--------|
(No tests exist — Android 12+ device-only)
## Duplicates
None
## ESCALATE
None
## Notes
Material You dynamic colors are only observable on Android 12+.

### Device pass 2026-08-26

Ran on ***REMOVED*** (Android 16 / SDK 36), logged in against a local Synapse.
Build provenance confirmed with `devctl.py build-id` before any measurement.

"Dynamic colors are available" and "dynamic colors are actually applied" are
different claims, and only the second one answers C1 — so the app was
instrumented (see `fluffy_chat_app.dart`'s `DevCtl` registration) to report
the platform's scheme, the app's own no-platform-input seed, and the color
actually applied, side by side. Then the **system** palette was changed and
the app re-launched:

| | system source | platform dynamic (dark) | applied | app's static seed (dark) |
|---|---|---|---|---|
| before | `home_wallpaper` | `ff9ccfd7` (teal) | `ff4ed8e9` (cyan) | `ffcfbcff` (purple) |
| after  | `preset FFB00020` | `fff8b6b2` (red) | `ffffb3b0` (red) | `ffcfbcff` (purple) |

The applied accent tracks the system palette across the change and is never
the static seed, which is what makes this a real observation rather than
"a `DynamicColorBuilder` appears in the widget tree". Note the applied value
is not byte-identical to the platform's own primary because the app re-seeds
its scheme from that color (`buildTheme(..., primaryColor ?? dark.primary)`)
— it stays in the same hue family, which is the intended behavior.

The system setting was changed via
`settings put secure theme_customization_overlay_packages` and **restored to
its original `home_wallpaper` / `TONAL_SPOT` value afterwards**, so no device
state was left modified by this pass.

SUMMARY: REQ-THEME-023 clauses=2 test=0 test-weak=0 e2e-tool=0 device-done=2 device-todo=0 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
