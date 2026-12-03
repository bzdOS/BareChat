// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Static guards over the Android release build: FLAG_SECURE, the developer
/// overlay switch, and the keep rules that let the keyboard survive R8.
///
/// Why these are source-reading tests and not behaviour tests: `flutter test`
/// runs Dart, and every invariant here is decided by Gradle (build types,
/// `buildConfigField`, minification) or by the Kotlin half. A compiled release
/// APK's BuildConfig cannot be observed from here, so the guard reads the files
/// that hold the invariant. The files are PARSED, not grepped: the gradle file
/// is split into brace-balanced blocks (string literals and comments blanked so
/// a brace inside either is not a boundary), `buildConfigField` calls are
/// resolved per build type the way Gradle resolves them (`defaultConfig` first,
/// the build type's own assignment overrides), and the proguard file is read as
/// a list of rule lines. A reworded but still-correct guard fails these tests;
/// the fix is to update the test, which puts the change in the diff a reviewer
/// reads.
///
/// The three groups used to be three files that each carried their own copy of
/// the brace-matching code; they share one copy here, and the extractor itself
/// is falsified below so a green guard means the pin was READ.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

// ---------------------------------------------------------------------------
// Shared extraction code
// ---------------------------------------------------------------------------

/// Blanks `//` comments, character for character (offsets preserved).
String _blankComments(String source) {
  final out = source.split('');
  for (var i = 0; i < source.length; i++) {
    if (source[i] == '/' && i + 1 < source.length && source[i + 1] == '/') {
      while (i < source.length && source[i] != '\n') {
        out[i] = ' ';
        i++;
      }
      if (i < source.length) out[i] = '\n';
    }
  }
  return out.join();
}

/// Blanks string literals and `//` comments, character for character, so a
/// brace inside either cannot be counted as a block boundary. Offsets are
/// preserved, which is what lets the caller slice the ORIGINAL text.
String _blankLiteralsAndComments(String source) {
  final out = source.split('');
  var inString = false;
  var inChar = false;
  for (var i = 0; i < source.length; i++) {
    final c = source[i];
    if (inString || inChar) {
      final closer = inString ? '"' : "'";
      out[i] = ' ';
      if (c == r'\' && i + 1 < source.length) {
        out[i + 1] = ' ';
        i++;
      } else if (c == closer) {
        inString = false;
        inChar = false;
      }
      continue;
    }
    if (c == '"') {
      inString = true;
      out[i] = ' ';
    } else if (c == "'") {
      inChar = true;
      out[i] = ' ';
    } else if (c == '/' && i + 1 < source.length && source[i + 1] == '/') {
      while (i < source.length && source[i] != '\n') {
        out[i] = ' ';
        i++;
      }
      if (i < source.length) out[i] = '\n';
    }
  }
  return out.join();
}

/// Brace balance of already-blanked source: 0 for a balanced block.
int _braceBalance(String source) {
  var depth = 0;
  for (final c in source.split('')) {
    if (c == '{') depth++;
    if (c == '}') depth--;
  }
  return depth;
}

/// A named `{ ... }` block out of [source], cut at its MATCHING closing brace,
/// or '' when there is no such block.
///
/// Cut at the first `}` instead, a block that opens a nested one is cut in
/// half: `release` in build.gradle.kts opens its signing decision as
/// `signingConfig = if (hasReleaseKeystore) { ... } else { ... }`, and a guard
/// that stops there cannot see a pin written further down. The MARKER is found
/// with comments blanked but literals intact (a marker can contain one:
/// `getByName("profile") {`); braces are counted with both blanked.
String _block(String source, String marker) {
  final start = _blankComments(source).indexOf(marker);
  if (start < 0) return '';
  final blanked = _blankLiteralsAndComments(source);
  var depth = 0;
  for (var i = start + marker.length - 1; i < source.length; i++) {
    final c = blanked[i];
    if (c == '{') {
      depth++;
    } else if (c == '}') {
      depth--;
      if (depth == 0) return source.substring(start, i + 1);
    }
  }
  return source.substring(start);
}

/// The block of one `buildTypes` entry, whichever of the three spellings the
/// file uses for it (`release {`, `getByName("profile") {`,
/// `create("profile") {`). Both wrong spellings of `profile` were measured not
/// to compile on this repository, so a guard has to know all three.
String _buildTypeBlock(String gradle, String buildType) {
  final buildTypes = _block(gradle, 'buildTypes {');
  for (final marker in [
    '$buildType {',
    'getByName("$buildType") {',
    'create("$buildType") {',
  ]) {
    final found = _block(buildTypes, marker);
    if (found.isNotEmpty) return found;
  }
  return '';
}

/// The right-hand side of `buildConfigField("boolean", [key], <rhs>)` in
/// [block] (comments ignored), or null when the block assigns no such field.
/// Returned raw, not parsed to a bool: `"false"` and
/// `devOverlayAllowed.toString()` are different guarantees, and only the first
/// is one no `-P` property can change.
String? _booleanField(String block, String key) {
  final match = RegExp(
    'buildConfigField\\(\\s*"boolean"\\s*,\\s*"$key"\\s*,\\s*([^\\n]*?)\\)\\s*(?:\\n|\$)',
  ).firstMatch(_blankComments(block));
  return match?.group(1)?.trim();
}

/// The value Gradle hands the app for the boolean [key] in a build of
/// [buildType]: `defaultConfig` first, then the build type's own assignment
/// overrides it. Scoped to the build type's own block, so release's pin cannot
/// answer for profile.
String? resolvedBuildConfigField(String gradle, String buildType, String key) =>
    _booleanField(_buildTypeBlock(gradle, buildType), key) ??
    _booleanField(_block(gradle, 'defaultConfig {'), key);

/// Whether a build is guaranteed to have the constant off, whatever `-P`
/// properties were passed: only a literal `"false"` says so.
bool isPinnedFalse(String? value) => value == '"false"';

/// The value of a simple `name = value` assignment in [block], or null.
String? _assignment(String block, String name) => RegExp(
  '(?:^|\\s)$name\\s*=\\s*([A-Za-z0-9_."]+)',
).firstMatch(_blankComments(block))?.group(1);

/// The rule lines of a proguard file: comments and blanks dropped, whitespace
/// collapsed.
List<String> _proguardRules(String source) => source
    .split('\n')
    .map((line) => line.trim().replaceAll(RegExp(r'\s+'), ' '))
    .where((line) => line.isNotEmpty && !line.startsWith('#'))
    .toList();

// ---------------------------------------------------------------------------
// FLAG_SECURE evaluation
// ---------------------------------------------------------------------------

/// The `if (...)` that decides whether FLAG_SECURE is *set*, taken from the
/// source immediately above the `addFlags` call.
String flagSetCondition(String activity) {
  final addIndex = activity.indexOf(
    'addFlags(WindowManager.LayoutParams.FLAG_SECURE)',
  );
  expect(addIndex, isNot(-1), reason: 'the set branch should exist');
  final start = activity.lastIndexOf('if (', addIndex);
  final end = activity.indexOf(') {', start);
  return activity.substring(start + 'if ('.length, end);
}

/// Minimal evaluator for the one boolean expression MainActivity decides the
/// flag with: `BuildConfig.SCREEN_CAPTURE_ALLOWED`, `!`, `&&`, `||` and
/// parentheses. The test evaluates the REAL condition out of the source
/// instead of restating it. [enabled] is the `setSecureFlag` argument as the
/// Dart side sent it; it is accepted and deliberately unused: the tests pass
/// it varying to prove the decision does not depend on it.
bool evaluateFlagCondition(
  String condition, {
  required bool enabled,
  required bool captureAllowed,
}) {
  final substituted = condition
      .replaceAll(
        'BuildConfig.SCREEN_CAPTURE_ALLOWED',
        captureAllowed ? 'true' : 'false',
      )
      .replaceAll('&&', ' and ')
      .replaceAll('||', ' or ')
      .replaceAll('!', ' not ')
      .replaceAll('(', ' ( ')
      .replaceAll(')', ' ) ');
  final tokens = substituted
      .split(RegExp(r'\s+'))
      .where((t) => t.isNotEmpty)
      .toList();
  var index = 0;

  String peek() => index < tokens.length ? tokens[index] : '';
  String take() => index < tokens.length ? tokens[index++] : '';

  late bool Function() orExpr;
  late bool Function() andExpr;
  late bool Function() notExpr;

  orExpr = () {
    var value = andExpr();
    while (peek() == 'or') {
      take();
      final right = andExpr();
      value = value || right;
    }
    return value;
  };
  andExpr = () {
    var value = notExpr();
    while (peek() == 'and') {
      take();
      // Evaluate the right operand before combining: `&&` short-circuits, and
      // a short-circuited parse would leave tokens unread and look like a
      // malformed expression instead of `false`.
      final right = notExpr();
      value = value && right;
    }
    return value;
  };
  notExpr = () {
    if (peek() == 'not') {
      take();
      return !notExpr();
    }
    if (peek() == '(') {
      take();
      final value = orExpr();
      expect(peek(), ')', reason: 'unbalanced parentheses in $condition');
      take();
      return value;
    }
    return take() == 'true';
  };

  final result = orExpr();
  expect(index, tokens.length, reason: 'trailing tokens in $condition');
  return result;
}

const String kDevOverlayName = 'barechat.devOverlay';

void main() {
  final gradle = _read('android/app/build.gradle.kts');
  final kotlin = _read(
    'android/app/src/main/kotlin/im/barechat/MainActivity.kt',
  );

  group('the gradle extractors themselves (falsification: a green guard means '
      'the pin was READ, not that the slice stopped short)', () {
    const nested = '''
android {
    defaultConfig {
        buildConfigField("boolean", "SCREEN_CAPTURE_ALLOWED", screenCaptureAllowed.toString())
    }
    buildTypes {
        release {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            buildConfigField("boolean", "SCREEN_CAPTURE_ALLOWED", "false")
        }
        debug {
            buildConfigField("boolean", "OTHER", "true")
        }
    }
}
''';

    test('it spans past a nested if/else to the pin below it', () {
      final block = _buildTypeBlock(nested, 'release');
      expect(
        block,
        contains('SCREEN_CAPTURE_ALLOWED'),
        reason: 'the pin sits below the nested signingConfig if/else',
      );
      expect(
        block,
        contains('signingConfigs.getByName("debug")'),
        reason: 'the nested else-branch is part of the release block',
      );
    });

    test('it stops at its own closing brace', () {
      final block = _buildTypeBlock(nested, 'release');
      expect(
        block,
        isNot(contains('OTHER')),
        reason: 'the sibling debug build type must not leak into release',
      );
      expect(block.trimRight(), endsWith('}'));
      expect(
        _braceBalance(block),
        0,
        reason: 'the extracted text must be brace-balanced',
      );
    });

    test('the naive first-brace cut is what this replaces, and it is wrong', () {
      final start = nested.indexOf('release {');
      final naive = nested.substring(
        start,
        start + nested.substring(start).indexOf('}'),
      );
      expect(
        naive,
        isNot(contains('"SCREEN_CAPTURE_ALLOWED", "false"')),
        reason: 'falsification: the old slice must be shown to lose the pin',
      );
      expect(
        _buildTypeBlock(nested, 'release'),
        contains('"SCREEN_CAPTURE_ALLOWED", "false"'),
        reason: 'and the extractor must recover it',
      );
    });

    test('a brace inside a string literal or a comment does not end the '
        'block', () {
      const tricky = '''
android {
    buildTypes {
        release {
            buildConfigField("string", "MAP", "{}")
            // a stray } in prose
            buildConfigField("boolean", "SCREEN_CAPTURE_ALLOWED", "false")
        }
    }
}
''';
      final block = _buildTypeBlock(tricky, 'release');
      expect(block, contains('SCREEN_CAPTURE_ALLOWED'));
      expect(
        block,
        contains('a stray } in prose'),
        reason: 'comments stay in the text, they just do not count',
      );
      expect(_braceBalance(_blankLiteralsAndComments(block)), 0);
    });

    test('the field resolver reads the build type, falls back to '
        'defaultConfig, and tells a literal from a derived value', () {
      expect(
        resolvedBuildConfigField(nested, 'release', 'SCREEN_CAPTURE_ALLOWED'),
        '"false"',
      );
      // debug assigns no such field: defaultConfig answers.
      expect(
        resolvedBuildConfigField(nested, 'debug', 'SCREEN_CAPTURE_ALLOWED'),
        'screenCaptureAllowed.toString()',
      );
      // A pin flipped to "true" must be reported as NOT pinned off.
      final flipped = nested.replaceFirst(
        '"SCREEN_CAPTURE_ALLOWED", "false"',
        '"SCREEN_CAPTURE_ALLOWED", "true"',
      );
      expect(
        isPinnedFalse(
          resolvedBuildConfigField(
            flipped,
            'release',
            'SCREEN_CAPTURE_ALLOWED',
          ),
        ),
        isFalse,
      );
      // A commented-out pin is not a pin.
      final commented = nested.replaceFirst(
        'buildConfigField("boolean", "SCREEN_CAPTURE_ALLOWED", "false")',
        '// buildConfigField("boolean", "SCREEN_CAPTURE_ALLOWED", "false")',
      );
      expect(
        isPinnedFalse(
          resolvedBuildConfigField(
            commented,
            'release',
            'SCREEN_CAPTURE_ALLOWED',
          ),
        ),
        isFalse,
      );
    });

    test('the proguard reader drops comments and collapses whitespace', () {
      expect(
        _proguardRules('# c\n\n-keep   class a.** { *; }\n  # d\n-dontwarn x\n'),
        ['-keep class a.** { *; }', '-dontwarn x'],
      );
    });
  });

  group('FLAG_SECURE release guard', () {
    test('the release build type pins SCREEN_CAPTURE_ALLOWED to false', () {
      expect(
        resolvedBuildConfigField(gradle, 'release', 'SCREEN_CAPTURE_ALLOWED'),
        '"false"',
        reason:
            'The release build type must set SCREEN_CAPTURE_ALLOWED to a '
            'literal false. Without this line a release build inherits the '
            'value of -Pbarechat.screenCapture and the audit switch becomes '
            'reachable in release.',
      );
      // and it is the release block's OWN field, not defaultConfig's.
      expect(
        _booleanField(
          _buildTypeBlock(gradle, 'release'),
          'SCREEN_CAPTURE_ALLOWED',
        ),
        '"false"',
      );
    });

    test('SCREEN_CAPTURE_ALLOWED is not derived from anything in release', () {
      expect(
        _blankComments(_buildTypeBlock(gradle, 'release')),
        isNot(contains('screenCaptureAllowed')),
        reason:
            'The release pin must be a literal false, not the '
            '`screenCaptureAllowed` variable. Referring to the variable would '
            'let -Pbarechat.screenCapture=true reach release.',
      );
    });

    test('the pin is a real override: defaultConfig does set the constant '
        'from the audit property', () {
      // Without this the pin could be satisfied on a build file where nothing
      // ever assigned the constant anywhere else, i.e. where the override is
      // meaningless rather than protective.
      expect(
        _booleanField(
          _block(gradle, 'defaultConfig {'),
          'SCREEN_CAPTURE_ALLOWED',
        ),
        'screenCaptureAllowed.toString()',
        reason:
            'defaultConfig is expected to assign the constant from the '
            'audit property; the release pin exists to override exactly that',
      );
    });

    test('the decision reads the constant and not the argument', () {
      final condition = flagSetCondition(kotlin);
      expect(
        condition,
        contains('!BuildConfig.SCREEN_CAPTURE_ALLOWED'),
        reason:
            'Setting FLAG_SECURE must be decided by the build constant. This '
            'is the single place the flag can be set or cleared.',
      );
      expect(
        condition,
        isNot(contains('enabled')),
        reason:
            'The setSecureFlag argument must not take part in the decision. '
            'A release that honours the setting lets the app be '
            'screenshotted, which is a separate decision.',
      );
    });

    test('the constant name matches on both sides of the wiring', () {
      expect(kotlin, contains('BuildConfig.SCREEN_CAPTURE_ALLOWED'));
      expect(
        _booleanField(
          _block(gradle, 'defaultConfig {'),
          'SCREEN_CAPTURE_ALLOWED',
        ),
        isNotNull,
        reason: 'Gradle must generate that same constant',
      );
    });

    test('the switch is absent from the Dart side', () {
      final dartSources = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .map((f) => f.readAsStringSync())
          .join('\n');
      expect(
        dartSources,
        isNot(contains('barechat.screenCapture')),
        reason:
            'The audit switch belongs in build.gradle.kts only. A Dart-side '
            'reference would make screen capture a runtime-reachable setting.',
      );
    });

    test('a capture-enabled build never sets the flag, whatever the setting', () {
      // A debug/profile build built with capture allowed: `adb screencap` must
      // not answer a black frame, and "hide app content in recents" defaults
      // on, so the old condition put the flag straight back.
      final condition = flagSetCondition(kotlin);
      for (final setting in [true, false]) {
        expect(
          evaluateFlagCondition(
            condition,
            enabled: setting,
            captureAllowed: true,
          ),
          isFalse,
          reason: 'Capture allowed: FLAG_SECURE must stay unset (setting=$setting).',
        );
      }
    });

    test('ordinary builds always set the flag, whatever the setting', () {
      // Every release build, and any debug/profile build without the switch,
      // sets FLAG_SECURE unconditionally, including with the setting off.
      final condition = flagSetCondition(kotlin);
      for (final setting in [true, false]) {
        expect(
          evaluateFlagCondition(
            condition,
            enabled: setting,
            captureAllowed: false,
          ),
          isTrue,
          reason: 'Capture not allowed: FLAG_SECURE must be set (setting=$setting).',
        );
      }
    });

    test('the setting default stays on in the product', () {
      final settings = _read('lib/barechat/generated/settings.g.dart');
      final row = RegExp(
        r"BcSettingRow\(\s*key: 'hideRecentsPreview'[\s\S]*?\),",
      ).firstMatch(settings);
      expect(row, isNotNull, reason: 'the setting row should exist');
      expect(
        row!.group(0),
        contains('defaultValue: 1'),
        reason:
            'hideRecentsPreview must keep defaulting to on. The capture switch '
            'overrides FLAG_SECURE in capture-enabled builds; it does not '
            'weaken the shipped privacy default.',
      );
    });
  });

  group('release build cannot carry the accessibility overlay', () {
    final app = _read('lib/widgets/fluffy_chat_app.dart');
    final devOverlay = _read('lib/barechat/features/dev_overlay.dart');

    test('the release build type pins DEV_OVERLAY_ALLOWED to a literal false', () {
      // The property is read into the constant in `defaultConfig` on purpose;
      // only the release override is the guarantee.
      expect(
        _booleanField(_buildTypeBlock(gradle, 'release'), 'DEV_OVERLAY_ALLOWED'),
        '"false"',
        reason:
            'the release build type must pin the overlay switch to a '
            'literal false, so `-Pbarechat.devOverlay` cannot put the overlay '
            'into a shipped build',
      );
    });

    test('the switch reaches Dart as a compile-time constant', () {
      expect(
        _blankComments(gradle),
        contains('"barechat.devOverlay"'),
        reason: 'the property is read at configuration time',
      );
      expect(
        _booleanField(_block(gradle, 'defaultConfig {'), 'DEV_OVERLAY_ALLOWED'),
        isNotNull,
      );
      expect(
        kotlin,
        contains('BuildConfig.DEV_OVERLAY_ALLOWED'),
        reason: 'MainActivity hands the constant to Dart',
      );
    });

    test('the overlay is gated on the switch the platform can change', () {
      expect(
        app,
        contains('DevOverlay.listenable'),
        reason:
            'a build-time constant cannot take the ribbon off a screen that '
            'is already up',
      );
      expect(
        app,
        isNot(contains('kDebugMode')),
        reason:
            'gating on kDebugMode alone is what put the overlay into the '
            'audit captures: audit frames are taken from debug builds',
      );
    });

    test('the flag is read once, before the first frame', () {
      expect(_read('lib/main.dart'), contains('await DevOverlay.load()'));
    });

    test("the framework's DEBUG banner follows the same switch", () {
      expect(
        app,
        contains('debugShowCheckedModeBanner: overlayAllowed'),
        reason:
            'the banner is drawn by the framework on every debug build, so it '
            'has to answer to the switch the audit build turns off, and to '
            'nothing else; with the release pin above this is what keeps the '
            'shipped build from drawing the ribbon',
      );
    });

    test('release resolves DEV_OVERLAY_ALLOWED to a literal false', () {
      expect(
        resolvedBuildConfigField(gradle, 'release', 'DEV_OVERLAY_ALLOWED'),
        '"false"',
        reason:
            'release must override defaultConfig with a literal, not with the '
            'property-derived variable',
      );
    });

    test('profile resolves DEV_OVERLAY_ALLOWED to a literal false', () {
      // `defaultConfig` assigns the constant from the property and only
      // `release` once overrode it, so the Android PROFILE build the UX audit
      // photographs carried the DEBUG ribbon and the accessibility FABs.
      expect(
        resolvedBuildConfigField(gradle, 'profile', 'DEV_OVERLAY_ALLOWED'),
        '"false"',
      );
    });

    test('debug is the one build type the property can still turn on', () {
      expect(
        isPinnedFalse(
          resolvedBuildConfigField(gradle, 'debug', 'DEV_OVERLAY_ALLOWED'),
        ),
        isFalse,
        reason:
            'debug inherits defaultConfig, i.e. `-Pbarechat.devOverlay`; '
            'pinning it would remove the switch instead of containing it',
      );
    });

    test('falsification: without the profile pin, profile resolves to the '
        'property and the guard goes red', () {
      final withoutProfilePin = gradle.replaceAll(
        RegExp(
          r'getByName\("profile"\) \{\s*buildConfigField\("boolean", '
          r'"DEV_OVERLAY_ALLOWED", "false"\)\s*\}',
        ),
        '',
      );
      expect(
        _buildTypeBlock(withoutProfilePin, 'profile'),
        isEmpty,
        reason: 'falsification setup: the profile block must be gone',
      );
      expect(
        isPinnedFalse(
          resolvedBuildConfigField(
            withoutProfilePin,
            'profile',
            'DEV_OVERLAY_ALLOWED',
          ),
        ),
        isFalse,
        reason: 'a missing pin must FAIL the guard, not pass quietly',
      );
    });

    test('falsification: release\'s pin does not answer for profile', () {
      expect(
        resolvedBuildConfigField(gradle, 'release', 'DEV_OVERLAY_ALLOWED'),
        isNotNull,
      );
      expect(
        _booleanField(_buildTypeBlock(gradle, 'profile'), 'DEV_OVERLAY_ALLOWED'),
        '"false"',
        reason: 'the pin has to be in the profile block itself',
      );
    });

    test('one false pulls BOTH consumers off: the ribbon and the overlay', () {
      expect(
        app,
        contains('debugShowCheckedModeBanner: overlayAllowed'),
        reason: 'the framework DEBUG ribbon is consumer 1',
      );
      expect(
        app,
        contains(
          'overlayAllowed\n'
          '                            ? AccessibilityTools(',
        ),
        reason: 'the accessibility FABs are consumer 2, on the same switch',
      );
      expect(
        kotlin,
        contains('"devOverlayAllowed" to BuildConfig.DEV_OVERLAY_ALLOWED'),
        reason: 'the value those consumers read is the resolved constant',
      );
    });

    test('the switch is a Dart compile-time define', () {
      expect(
        RegExp(
          r'String\.fromEnvironment\(\s*kDevOverlayDefine',
        ).hasMatch(devOverlay),
        isTrue,
        reason: 'the non-Android path reads the switch at compile time',
      );
      expect(devOverlay, contains('kDevOverlayDefine ='));
    });

    test('the define uses the same property name as the Android one', () {
      expect(
        devOverlay,
        contains("'barechat.devOverlay'"),
        reason: '`-Pbarechat.devOverlay` and `--dart-define=` are one switch',
      );
      expect(_blankComments(gradle), contains('"barechat.devOverlay"'));
      expect(kDevOverlayName, 'barechat.devOverlay');
    });

    test('a build that passes no switch keeps the old behaviour', () {
      expect(
        devOverlay,
        contains("defaultValue: 'unset'"),
        reason: 'the unset case has to be distinguishable from true',
      );
      expect(
        devOverlay,
        contains('return kDebugMode;'),
        reason: 'the unset case resolves to the build mode',
      );
    });

    test('an unset define cannot turn the overlay on in a release build', () {
      final allowedByDefault = devOverlay.substring(
        devOverlay.indexOf('allowedByDefault'),
      );
      final trueBranch = allowedByDefault.indexOf("== 'true'");
      final fallback = allowedByDefault.indexOf('return kDebugMode;');
      expect(trueBranch, greaterThan(-1), reason: 'an explicit true is honoured');
      expect(
        fallback,
        greaterThan(trueBranch),
        reason: 'it must be reached before the build-mode fallback',
      );
    });

    test('the Android platform channel still wins on Android', () {
      expect(devOverlay, contains('TargetPlatform.android'));
      expect(
        devOverlay,
        isNot(contains('_allowed = kDebugMode;')),
        reason:
            'the old unconditional overwrite dropped a good answer from the '
            'channel; the fallback has to be the compile-time switch',
      );
    });
  });

  group('the keyboard path survives the release build\'s shrinker', () {
    // The failure is SILENT: the text input channel never reaches the
    // platform, nothing throws, and a focused field looks like a field whose
    // keyboard refuses to open. Only reading the rule file can catch it.
    final rules = _proguardRules(_read('android/app/proguard-rules.pro'));

    test('the release build really is the shrunk one', () {
      // Without this the keeps would be untested ceremony.
      final release = _buildTypeBlock(gradle, 'release');
      expect(_assignment(release, 'isMinifyEnabled'), 'true');
      expect(_assignment(release, 'isShrinkResources'), 'true');
    });

    test('the text input plugin is kept whole', () {
      expect(rules, contains('-keep class io.flutter.plugin.editing.** { *; }'));
    });

    test('the text input channel is kept whole', () {
      expect(
        rules,
        contains(
          '-keep class io.flutter.embedding.engine.systemchannels.** { *; }',
        ),
      );
    });

    test('the rule file is not silently emptied again', () {
      expect(
        rules.length,
        greaterThanOrEqualTo(3),
        reason:
            'the file held a single rule for months while the release build '
            'shrank; add new rules as keeps, not as a file rewrite',
      );
    });
  });
}
