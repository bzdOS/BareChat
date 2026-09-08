<!-- SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!--

SPDX-License-Identifier: AGPL-3.0-or-later
-->

# Contributing to BareChat

Contributions are welcome. Review capacity is limited, so the guidelines below
exist to make a pull request cheap to review rather than to add ceremony.

Start with [`README.md`](README.md) for the build, and [`HANDOFF.md`](HANDOFF.md)
for the architecture — especially the FFI conventions, which are easy to get
subtly wrong.

## Pull requests

1. Always open a pull request; don't push to `main`.
2. One pull request should change **one** thing. Split large changes up.
3. Prefer few, meaningful commits with [Conventional Commits](https://www.conventionalcommits.org)
   messages. Squash fixup noise before asking for review.
4. Rebase rather than merging `main` into your branch.
5. [Sign your commits](https://docs.github.com/en/authentication/managing-commit-signature-verification/signing-commits).
6. For anything beyond a few lines, open an issue first (or reference one) and
   agree on the approach before implementing. This is the cheapest way to avoid
   a declined pull request.
7. Prefer the simple, maintainable solution over the clever one.

### On AI-assisted contributions

Large parts of this codebase were written with LLM assistance, and there is no
prohibition on using one. There *is* a hard requirement: you are responsible for
every line you submit. That means you have read it, you can explain why it is
correct, it is covered by a test where a test is possible, and you have actually
run it. Unreviewed generated code, invented API calls, and tests written to pass
rather than to check something will be rejected on sight — the same standard as
unreviewed hand-written code, just easier to produce by accident.

## Claims and evidence

BareChat tracks what it actually does in [`requirements/`](requirements):
`map/*.xml` states requirements as Actor–Action–Goal–Verify, `audit/*.xml` gives
each a verdict with quoted evidence.

If your change makes a requirement true, update its audit entry in the same pull
request and regenerate:

```bash
python3 scripts/regen_features.py --write
dart run tool/gen.dart
```

Two rules matter here:

- **`implemented` means verified, not merely written.** Correct-looking code with
  no evidence it works stays `missing`.
- **There is no `partial` verdict.** If half a requirement holds and half does
  not, split it into two requirements and answer each decisively.

## Code style

BareChat aims to be minimal, in the code as much as in the UI. Keep it clean,
simple, and readable.

### Directory structure

```
lib/
├─ barechat/               new code goes here
│  ├─ backend/             the FFI boundary — every call into Rust
│  ├─ features/            feature logic (deep links, push, media, …)
│  ├─ ui/                  BareChat's own screens and widgets
│  └─ generated/           generated — never hand-edit
├─ config/                 constants, styles, configuration
├─ utils/                  helpers and extensions
├─ pages/                  screens inherited from FluffyChat (Controller + View pairs)
├─ widgets/                shared widgets
└─ main.dart

native/barechat_core/      the Rust crate (cdylib over matrix-rust-sdk)
test/barechat/             tests for the BareChat layer
```

New code belongs under `lib/barechat/`. The directories outside it are inherited
from FluffyChat and are being replaced progressively; edit them when a change
genuinely belongs there, not as the default.

The business model lives in `matrix-rust-sdk`, reached through
`lib/barechat/backend/`. Do not build a second Matrix model in Dart — extend the
backend boundary instead.

### The FFI boundary

Every call into Rust goes through `lib/barechat/backend/`. Rust owns all
long-running work (sync, sends, uploads) as jobs; Dart starts a job and polls for
completion. No Rust code runs on Dart's main isolate, and no Dart callback is
ever invoked from a Rust thread. Adding a feature that needs new native
behaviour means adding a job, not a callback — see `HANDOFF.md`.

### Separation of controllers and views

Inherited pages split view and controller logic: a stateful widget is the
controller, and its `build` returns a stateless view that receives the state as
its only parameter.

```dart
// /lib/pages/enter_name/enter_name.dart
class EnterName extends StatefulWidget {
  const EnterName({super.key});

  @override
  EnterNameController createState() => EnterNameController();
}

class EnterNameController extends State<EnterName> {
  final TextEditingController textEditingController = TextEditingController();
  String name = 'Unknown';

  /// Changes the name to the content of the text field. If the field is empty,
  /// this breaks off and shows a SnackBar.
  void setNameAction() {
    if (textEditingController.text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('You have not entered your name')),
      );
      return;
    }
    setState(() => name = textEditingController.text);
  }

  @override
  Widget build(BuildContext context) => EnterNameView(this);
}
```

```dart
// /lib/pages/enter_name/enter_name_view.dart
class EnterNameView extends StatelessWidget {
  final EnterNameController controller;

  const EnterNameView(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Your name: ${controller.name}')),
      body: Center(
        child: TextField(controller: controller.textEditingController),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: controller.setNameAction,
        child: const Icon(Icons.save),
      ),
    );
  }
}
```

A view describes the view: it takes the current state, builds the widget tree,
and pipes callbacks back. Anything more involved than an `if`/`switch` belongs in
the controller or a helper under `lib/utils/`. Actions are methods on the
controller — so the view never has to pass parameters — and carry dartdoc
comments.

File names are `lower_snake_case`. Views end in `View`, controllers in
`Controller`.

### Formatting and analysis

```bash
dart format lib test
flutter analyze lib/barechat/
```

Formatting is not optional, and new code must not add analyzer errors or
warnings. Static analysis uses [flutter_lints](https://pub.dev/packages/flutter_lints)
plus the extra rules in `analysis_options.yaml`.

### Licensing headers

The repository is [REUSE](https://reuse.software/)-compliant: every file carries
`SPDX-FileCopyrightText` and `SPDX-License-Identifier` headers. New files need
them too. Do not remove or rewrite existing copyright lines — AGPL-3.0-or-later
requires them to be preserved.

## Tests

```bash
flutter test
cargo test --manifest-path native/barechat_core/Cargo.toml
```

A change to behaviour needs a test that would fail without it. Integration tests
need Docker:

```bash
./scripts/prepare_integration_test.sh
flutter test integration_test/mobile_test.dart
```
