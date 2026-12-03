// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Debug-only VM Service driver: exposes [DevCtl]'s state snapshot and a
/// semantics-based "find and activate" primitive over `dart:developer`
/// service extensions, so `scripts/devctl.py` can drive and inspect the app
/// the same way on every platform the Dart VM Service reaches (desktop,
/// Android via port-forward, ...) instead of shelling out to
/// `uiautomator`/`xdotool`, which is Android-only and coordinate-based.
///
/// ## Why this exists
///
/// `dev_diagnostics.dart`'s file-poll protocol (`devctl.req` /
/// `devctl.state.json`) already solved "read state without a rebuild". It
/// does not solve "act on the UI without clicking on coordinates" — the
/// project's `tree`/`tap` commands only work on Android, by shelling out to
/// `adb shell uiautomator dump`, which reads the ANDROID accessibility tree
/// (not Flutter's own), and `xdotool`-style coordinate clicking is
/// unreliable on `InkWell`/`ElevatedButton` and does not exist at all under
/// a Wayland session with no X server.
///
/// The Dart VM Service is available on every platform Flutter targets in
/// debug/profile builds (it is what DevTools/`flutter attach` use), so a
/// service extension registered here is reachable identically from Linux,
/// Windows, macOS and Android (module `dart:developer`'s `registerExtension`
/// is platform-independent; only *discovering the URI* differs by platform
/// -- see `scripts/devctl.py`'s `vmservice` module for that).
///
/// ## What it adds over dev_diagnostics.dart
///
/// - `ext.barechat.state` -- identical payload to [DevCtl.snapshot], but
///   returned synchronously over the VM Service RPC instead of polled from a
///   file. No 500ms poll latency, no request/response file pair.
/// - `ext.barechat.semantics` -- dumps Flutter's own semantics tree (label,
///   global rect, available actions) for every visible node. This is the
///   real Flutter widget tree as exposed to assistive technology, not an
///   OS-level accessibility dump -- so it is meaningful on every platform,
///   and a node absent from it is, simultaneously, an a11y defect.
/// - `ext.barechat.activate` -- finds the single semantics node whose label
///   contains a given substring (case-insensitively) and invokes
///   [SemanticsAction.tap] on it directly through [SemanticsOwner], with no
///   coordinates, no window-system input synthesis, and no dependency on a
///   compositor existing at all. This is why it works headless under Xvfb
///   and equally under Wayland with no `ydotool`/`wtype` installed: nothing
///   here goes through the OS input stack.
/// - `ext.barechat.scroll` -- invokes [SemanticsAction.scrollDown] /
///   [SemanticsAction.scrollUp] on a node BY ID (the id a snapshot or
///   `ext.barechat.semantics` already reported), again through
///   [SemanticsOwner.performAction] with no coordinates. This exists because
///   `ListView`/sliver children are built lazily: a settings section below
///   the fold contributes no semantics nodes at all until something scrolls
///   the viewport that contains it, and neither Tab-navigation nor
///   coordinate clicking can be relied on to do that (see
///   `check_ui_snapshot.py`'s PARTIAL-capture check, which is what surfaces
///   the id to scroll in the first place).
/// - `ext.barechat.setText` -- replaces the text of a node BY ID via
///   [SemanticsAction.setText], for any node whose `actions` list contains
///   `setText`. Same id-exact rule as `scroll`.
/// - `ext.barechat.tap` -- invokes an action on a node BY ID, requiring the
///   caller to quote the exact [SemanticsAction] name from that node's
///   `actions` list.
///   `setText` and `tap` are deliberately id-addressed and never fall back to
///   a label match: `ext.barechat.activate`'s substring-plus-smallest-area
///   pick lands on a login screen's password-visibility toggle (72x72) rather
///   than the password field (600x84), which reads as "it worked" while
///   focusing the wrong node.
///
/// ## Cost in release builds
///
/// None by default. [start] returns immediately unless [kIntrospectionActive]
/// (debug builds, or release builds compiled with
/// `--dart-define=BARECHAT_INSPECT=true`), exactly like [DevCtl.start] -- no
/// extensions are registered, [ensureSemantics] is never called, so
/// semantics are not force-enabled for a screen reader user who has not
/// asked for them in production releases.
library;

import 'dart:convert';
import 'dart:developer' as developer;

import 'package:barechat/barechat/features/dev_diagnostics.dart';
import 'package:barechat/barechat/features/dev_media_seek.dart';
import 'package:barechat/config/build_info.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;

/// Registers the `ext.barechat.*` VM Service extensions. No-op unless
/// [kIntrospectionActive] (debug builds, or release builds compiled with
/// `BARECHAT_INSPECT=true`), or if called more than once (idempotent, like
/// [DevCtl.start]).
///
/// Must run after [WidgetsFlutterBinding.ensureInitialized] so
/// [RendererBinding.instance] exists.
class DevVmService {
  DevVmService._();

  static bool _started = false;
  static SemanticsHandle? _semanticsHandle;

  /// The semantics owner for BareChat's single window. `RendererBinding.
  /// renderViews` supports multiple views (Flutter's multi-window story);
  /// this app only ever creates one, so the first is always the right one --
  /// revisit if BareChat ever renders into more than one [FlutterView].
  static SemanticsOwner? _primarySemanticsOwner() {
    final views = RendererBinding.instance.renderViews;
    return views.isEmpty ? null : views.first.owner?.semanticsOwner;
  }

  /// Depth-first search for the node whose id equals [wanted], starting at
  /// [start].
  ///
  /// Ids come from `ext.barechat.semantics` (or a captured snapshot) and are
  /// matched EXACTLY -- never by label substring, and never by "smallest
  /// area". That is not a stylistic preference: the eye toggle on a login
  /// field is 72x72 while the field itself is 600x84, so any area-based or
  /// substring-based pick lands on the toggle instead of the field and looks
  /// like it worked.
  static SemanticsNode? _findById(SemanticsNode start, int wanted) {
    if (start.id == wanted) return start;
    SemanticsNode? found;
    start.visitChildren((child) {
      found = _findById(child, wanted);
      return found == null;
    });
    return found;
  }

  /// purpose: The `ext.barechat.seek` handler. A static method, not an inline
  /// closure, so a test can call it without a VM service connection.
  static Future<developer.ServiceExtensionResponse> seekExtension(
    String method,
    Map<String, String> params,
  ) async {
    // `kind` names which player: "video" (fullscreen preview) or "audio"
    // (voice-message bar). `fraction` (0.0–1.0) is preferred over an
    // absolute `positionMs` because the caller usually knows "seek to the
    // middle" and does not know the media duration ahead of time — and
    // asking for a fraction when the duration is still unknown lets the
    // extension report "not ready" instead of silently seeking to 0.
    final kind = params['kind'] ?? '';
    if (kind != 'video' && kind != 'audio') {
      return developer.ServiceExtensionResponse.error(
        developer.ServiceExtensionResponse.invalidParams,
        jsonEncode({
          'error':
              'missing/invalid required param "kind" ("video" or "audio"); '
              'got "$kind"',
          'available': DevMediaSeek.available(),
        }),
      );
    }
    final seek = kind == 'video'
        ? DevMediaSeek.videoSeek
        : DevMediaSeek.audioSeek;
    final position = kind == 'video'
        ? DevMediaSeek.videoPosition
        : DevMediaSeek.audioPosition;
    final duration = kind == 'video'
        ? DevMediaSeek.videoDuration
        : DevMediaSeek.audioDuration;
    if (seek == null) {
      // Distinct from "player present but not ready": a caller seeking the
      // wrong kind, or seeking before opening the player, needs a
      // different fix than one that raced an in-flight load.
      return developer.ServiceExtensionResponse.error(
        developer.ServiceExtensionResponse.extensionError,
        jsonEncode({
          'error': 'no $kind player is currently mounted/registered',
          'available': DevMediaSeek.available(),
          'hint':
              kind == 'video'
                  ? 'open the fullscreen video player first '
                      '(activate "Play video" / a video tile)'
                  : 'start playing a voice message first '
                      '(activate the play button on its bubble)',
        }),
      );
    }
    final total = duration?.call();
    final Duration target;
    final rawFraction = params['fraction'];
    final rawMs = params['positionMs'];
    if (rawFraction != null) {
      // A fraction is meaningless without the total, so this param alone
      // needs the duration. An absolute position does not: the player can
      // seek to a known millisecond offset while the platform still
      // reports no duration (just_audio opens the source, flips the UI to
      // "ready" via onPlayerStateChanged, and only later emits
      // onDurationChanged), so requiring it there blocked the one path
      // that would have worked.
      if (total == null || total.inMilliseconds <= 0) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          jsonEncode({
            'error':
                '$kind player is mounted but not ready (duration unknown — '
                'still loading/initializing); use "positionMs" to seek to '
                'an absolute offset',
          }),
        );
      }
      final f = double.tryParse(rawFraction);
      if (f == null || f < 0.0 || f > 1.0) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.invalidParams,
          jsonEncode({
            'error':
                'param "fraction" must be a number in [0.0, 1.0]; '
                'got "$rawFraction"',
          }),
        );
      }
      target = Duration(
        milliseconds: (total.inMilliseconds * f).round(),
      );
    } else if (rawMs != null) {
      final ms = int.tryParse(rawMs);
      if (ms == null || ms < 0) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.invalidParams,
          jsonEncode({
            'error':
                'param "positionMs" must be a non-negative integer; '
                'got "$rawMs"',
          }),
        );
      }
      target = Duration(milliseconds: ms);
    } else {
      return developer.ServiceExtensionResponse.error(
        developer.ServiceExtensionResponse.invalidParams,
        jsonEncode({
          'error':
              'one of "fraction" (0.0–1.0 of total) or "positionMs" '
              '(absolute) is required',
        }),
      );
    }
    final before = position?.call();
    await seek(target);
    // The position stream / controller listener updates asynchronously;
    // wait a few frames so the reported "after" is the settled value, not
    // the still-stale one the seek just enqueued.
    for (var i = 0; i < 5; i++) {
      await WidgetsBinding.instance.endOfFrame;
    }
    final after = position?.call();
    return developer.ServiceExtensionResponse.result(
      jsonEncode({
        'seeked': true,
        'kind': kind,
        'positionBeforeMs': before?.inMilliseconds,
        'positionAfterMs': after?.inMilliseconds,
        'durationMs': total?.inMilliseconds,
        'buildId': DevCtl.instance.snapshot()['buildId'],
      }),
    );
  }

  static void start() {
    if (!kIntrospectionActive || _started) return;
    _started = true;

    // Force the semantics tree to exist even with no screen reader attached
    // -- otherwise SemanticsOwner is null until one is. Holding the handle
    // for the app's lifetime is exactly what a screen reader would do; this
    // is a debug-only choice and never happens in release (see class doc).
    _semanticsHandle = SemanticsBinding.instance.ensureSemantics();

    developer.registerExtension('ext.barechat.state', (method, params) async {
      return developer.ServiceExtensionResponse.result(
        jsonEncode(DevCtl.instance.snapshot()),
      );
    });

    developer.registerExtension('ext.barechat.semantics', (
      method,
      params,
    ) async {
      final nodes = <Map<String, Object?>>[];
      // `inherited` accumulates the transforms of every ancestor. It has to
      // be threaded through the walk because SemanticsNode.transform is
      // PARENT-relative and SemanticsNode has no getTransformTo() -- there is
      // no way to ask a node for its global position after the fact.
      // depth + parentId make the flat list reconstructable into a tree.
      // Without them a snapshot cannot answer any question about STRUCTURE --
      // sibling grouping, nesting, or "five hint lines in a row" -- only
      // questions about individual nodes.
      void visit(
        SemanticsNode node,
        Matrix4 inherited,
        int depth,
        int? parentId,
      ) {
        final global = node.transform == null
            ? inherited
            : (inherited.clone()..multiply(node.transform!));
        final data = node.getSemanticsData();
        final label = data.attributedLabel.string;
        final value = data.attributedValue.string;
        // SemanticsData.tooltip is a separate accessible name from label and
        // screen readers announce it, so omitting it makes every tooltip-only
        // control look unlabeled.
        final tooltip = data.tooltip;
        // `node.transform` is the transform relative to this node's PARENT,
        // not to the root, so applying it alone gives a rect in the parent's
        // coordinate space -- which is why an earlier version reported many
        // nodes anchored at [0,0] with correct width/height and wrong
        // position. `getTransformTo(null)` accumulates the whole ancestor
        // chain, which is what a global rect actually requires.
        final rect = MatrixUtils.transformRect(global, node.rect);
        // Deliberately NOT filtered on having a label. An earlier version
        // required `label.isNotEmpty || value.isNotEmpty`, which silently
        // dropped every unlabeled node from the dump -- so a screen whose
        // controls have no labels looked like a screen with no controls, and
        // the instrument built to FIND missing labels was hiding exactly
        // them. A UX pass on 2026-08-27 reported ~20 toolbar buttons as
        // "absent from the semantics tree" because of this. An actionable
        // node with no label is the single most useful thing this dump can
        // report, so it is now included and flagged.
        final actionable = data.actions != 0;
        // Three distinct states, and collapsing them loses the useful
        // distinction: a label is findable AND announced; a tooltip alone is
        // announced but NOT findable by label (so automation fails while a
        // screen-reader user is fine); neither is a real accessibility defect.
        final named = label.isNotEmpty || tooltip.isNotEmpty;
        if (!rect.isEmpty && (named || value.isNotEmpty || actionable)) {
          nodes.add({
            'id': node.id,
            'depth': depth,
            'parent': ?parentId,
            // Only the flags the static checks actually need, named
            // explicitly rather than dumped wholesale: `hasFlag` is
            // deprecated in favour of `flagsCollection`, whose fields are
            // named rather than enumerable. These are what keep a check from
            // crying wolf -- an empty label on a TEXT FIELD is legitimate, on
            // a BUTTON it is a defect, and a HIDDEN node should not be judged
            // at all.
            'flags': <String>[
              if (data.flagsCollection.isButton) 'button',
              if (data.flagsCollection.isTextField) 'textField',
              if (data.flagsCollection.isHeader) 'header',
              if (data.flagsCollection.isImage) 'image',
              if (data.flagsCollection.isLink) 'link',
              if (data.flagsCollection.isHidden) 'hidden',
              if (data.flagsCollection.isObscured) 'obscured',
              if (data.flagsCollection.isReadOnly) 'readOnly',
              if (data.flagsCollection.isMultiline) 'multiline',
              if (data.flagsCollection.isSlider) 'slider',
            ],
            'label': label,
            if (tooltip.isNotEmpty) 'tooltip': tooltip,
            if (label.isEmpty && tooltip.isNotEmpty && actionable)
              'TOOLTIP_ONLY_NOT_FINDABLE_BY_LABEL': true,
            if (!named && actionable) 'UNLABELED_ACTIONABLE': true,
            if (value.isNotEmpty) 'value': value,
            'rect': [rect.left, rect.top, rect.right, rect.bottom],
            'actions': data.actions == 0
                ? <String>[]
                : SemanticsAction.values
                      .where(data.hasAction)
                      .map((a) => a.name)
                      .toList(),
          });
        }
        node.visitChildren((child) {
          visit(child, global, depth + 1, node.id);
          return true;
        });
      }

      final root = _primarySemanticsOwner()?.rootSemanticsNode;
      if (root != null) visit(root, Matrix4.identity(), 0, null);
      // Window size is part of the measurement: every geometric finding a
      // snapshot yields (tap target under 48dp, off-screen text, overlapping
      // rects) is a function of it, so snapshots taken at different sizes are
      // not comparable.
      //
      // Read off the same view whose semantics tree was just walked, so size
      // and rects cannot come from different windows. From flutterView rather
      // than RenderView.size, which is only valid after layout.
      final views = RendererBinding.instance.renderViews;
      final fv = views.isEmpty ? null : views.first.flutterView;
      final dpr = fv?.devicePixelRatio;
      final logical = fv == null || dpr == null || dpr == 0
          ? null
          : fv.physicalSize / dpr;
      return developer.ServiceExtensionResponse.result(
        jsonEncode({
          'buildId': DevCtl.instance.snapshot()['buildId'],
          'windowW': ?logical?.width,
          'windowH': ?logical?.height,
          'devicePixelRatio': ?dpr,
          'nodes': nodes,
        }),
      );
    });

    developer.registerExtension('ext.barechat.activate', (
      method,
      params,
    ) async {
      final pattern = (params['label'] ?? '').toLowerCase();
      if (pattern.isEmpty) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.invalidParams,
          jsonEncode({'error': 'missing required param "label"'}),
        );
      }
      final owner = _primarySemanticsOwner();
      final root = owner?.rootSemanticsNode;
      if (owner == null || root == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          jsonEncode({'error': 'no semantics tree available'}),
        );
      }
      final matches = <SemanticsNode>[];
      void visit(SemanticsNode node) {
        final data = node.getSemanticsData();
        if (data.attributedLabel.string.toLowerCase().contains(pattern)) {
          matches.add(node);
        }
        node.visitChildren((child) {
          visit(child);
          return true;
        });
      }

      visit(root);
      if (matches.isEmpty) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          jsonEncode({'error': 'no semantics node matches "$pattern"'}),
        );
      }
      // Prefer a node that can actually be activated over one that merely
      // contains the matching text (e.g. a caption like "Try matrix.org to
      // explore." also matches the pattern "matrix.org" and, being a
      // one-line label, can even be *smaller* than the button it is
      // captioning -- discovered while building this against BareChat's
      // own login screen). Among nodes with an action, smallest area wins,
      // same rule devctl.py's Android `tap` already uses: a substring also
      // matches an ancestor spanning the whole screen, and acting on that
      // hits the wrong control.
      SemanticsAction? actionFor(SemanticsNode n) {
        final d = n.getSemanticsData();
        if (d.hasAction(SemanticsAction.tap)) return SemanticsAction.tap;
        if (d.hasAction(SemanticsAction.longPress)) {
          return SemanticsAction.longPress;
        }
        return null;
      }

      double area(SemanticsNode n) {
        final r = n.transform == null
            ? n.rect
            : MatrixUtils.transformRect(n.transform!, n.rect);
        return r.width * r.height;
      }

      final actionable = matches.where((n) => actionFor(n) != null).toList()
        ..sort((a, b) => area(a).compareTo(area(b)));
      final node = actionable.isNotEmpty
          ? actionable.first
          : (matches.toList()..sort((a, b) => area(a).compareTo(area(b))))
                .first;
      final data = node.getSemanticsData();
      final action = actionFor(node);
      if (action == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          jsonEncode({
            'error':
                'matched "${data.attributedLabel.string}" but it exposes '
                'no tap/longPress action',
          }),
        );
      }
      owner.performAction(node.id, action);
      return developer.ServiceExtensionResponse.result(
        jsonEncode({
          'activated': data.attributedLabel.string,
          'action': action.name,
          'buildId': DevCtl.instance.snapshot()['buildId'],
        }),
      );
    });

    developer.registerExtension('ext.barechat.scroll', (method, params) async {
      final rawId = params['id'] ?? '';
      final id = int.tryParse(rawId);
      if (id == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.invalidParams,
          jsonEncode({
            'error':
                'missing/invalid required param "id" (integer '
                'semantics node id, from ext.barechat.semantics or a captured '
                'snapshot)',
          }),
        );
      }
      // Deliberately the RAW SemanticsAction name ("scrollUp"/"scrollDown"),
      // not an abstracted "up the page"/"down the page" direction. Those two
      // are NOT the same thing: Flutter names these actions after the finger
      // GESTURE, not the page direction, and which gesture reveals "more
      // content" depends on the scrollable's axisDirection -- for a normal
      // top-to-bottom list, revealing content further down the page means
      // invoking scrollUp (see scroll_position.dart's
      // _updateSemanticActions: axisDirection.down maps forward->scrollUp,
      // backward->scrollDown), while a reversed list (axisDirection.up, e.g.
      // a chat timeline built bottom-up) has it the other way round. Guessing
      // "down means scrollDown" would silently drive the wrong action on
      // exactly the screens this tool is for. The action names already
      // appear verbatim in ext.barechat.semantics' `actions` list and in
      // check_ui_snapshot.py's PARTIAL report, so asking the caller to quote
      // one back removes the guess entirely.
      final actionName = params['action'] ?? '';
      const allowed = {
        SemanticsAction.scrollUp,
        SemanticsAction.scrollDown,
        SemanticsAction.scrollLeft,
        SemanticsAction.scrollRight,
      };
      SemanticsAction? parsed;
      for (final a in allowed) {
        if (a.name == actionName) {
          parsed = a;
          break;
        }
      }
      if (parsed == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.invalidParams,
          jsonEncode({
            'error':
                'param "action" must be one of scrollUp, '
                'scrollDown, scrollLeft, scrollRight (the exact SemanticsAction '
                'name, as shown in a snapshot\'s "actions" list) -- got '
                '"$actionName"',
          }),
        );
      }
      final action = parsed;
      final owner = _primarySemanticsOwner();
      final root = owner?.rootSemanticsNode;
      if (owner == null || root == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          jsonEncode({'error': 'no semantics tree available'}),
        );
      }

      final target = _findById(root, id);
      if (target == null) {
        // Distinct from "found but not scrollable": a caller passing a stale
        // id (the tree was rebuilt since the id was captured) must not be
        // told the same thing as a caller passing a live id that just isn't
        // scrollable -- those need different fixes.
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          jsonEncode({
            'error':
                'no semantics node with id $id in the current '
                'tree (stale id from a previous capture, or it never existed)',
          }),
        );
      }

      final data = target.getSemanticsData();
      final label = data.attributedLabel.string;
      final isScrollable =
          data.scrollPosition != null ||
          data.scrollExtentMax != null ||
          data.scrollExtentMin != null;

      if (!data.hasAction(action)) {
        // A scrollable node whose position is already at the extent in this
        // direction stops OFFERING the action (Flutter's viewport semantics
        // withdraws it), so "no action" covers two different situations that
        // must not be reported the same way: a genuinely non-scrollable node
        // (a plain label, e.g.) vs a scrollable one that has nothing further
        // to reveal. Silence here is exactly the failure mode this tool
        // exists to avoid, so both are returned as explicit non-success
        // results with a `scrolled: false` and a `reason`, never as a bare
        // "ok".
        if (isScrollable) {
          return developer.ServiceExtensionResponse.result(
            jsonEncode({
              'scrolled': false,
              'reason': 'atExtent',
              'id': id,
              'label': label,
              'action': action.name,
              'scrollPosition': data.scrollPosition,
              'scrollExtentMin': data.scrollExtentMin,
              'scrollExtentMax': data.scrollExtentMax,
              'message':
                  'node $id ("$label") does not currently offer '
                  '${action.name} (position=${data.scrollPosition}, '
                  'min=${data.scrollExtentMin}, max=${data.scrollExtentMax}); '
                  'it is scrollable but already at that extent, or the other '
                  'direction is the one that has content',
            }),
          );
        }
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          jsonEncode({
            'error':
                'node $id ("$label") offers no ${action.name} action; '
                'it is not a scrollable node (actions: '
                '${data.actions == 0 ? 'none' : SemanticsAction.values.where(data.hasAction).map((a) => a.name).join(',')})',
          }),
        );
      }

      final before = data.scrollPosition;
      owner.performAction(id, action);
      // performAction only ENQUEUES the scroll; the viewport's new offset
      // (and any newly-built lazy children) only exist after layout runs.
      // Waiting a few end-of-frame callbacks -- rather than trusting
      // performAction's return -- is exactly what stops "no error" from
      // being reported as "scrolled" when nothing actually moved.
      for (var i = 0; i < 5; i++) {
        await WidgetsBinding.instance.endOfFrame;
      }

      final freshRoot = _primarySemanticsOwner()?.rootSemanticsNode;
      final after = freshRoot == null ? null : _findById(freshRoot, id);
      final afterData = after?.getSemanticsData();
      final afterPos = afterData?.scrollPosition;
      final moved = before != null && afterPos != null && afterPos != before;

      return developer.ServiceExtensionResponse.result(
        jsonEncode({
          'scrolled': moved,
          'reason': moved ? 'moved' : 'noMovement',
          'id': id,
          'label': label,
          'action': action.name,
          'scrollPositionBefore': before,
          'scrollPositionAfter': afterPos,
          'buildId': DevCtl.instance.snapshot()['buildId'],
        }),
      );
    });

    // REQ-E2EE-026 is unrelated; this pair exists because a login field whose
    // value is hidden from semantics (`hideValueFromSemantics`) still offers
    // `tap` to focus it, and `ext.barechat.activate` could only find nodes by
    // label SUBSTRING with a smallest-area tiebreak -- which on a login screen
    // picks the password-visibility eye (72x72) instead of the field itself
    // (600x84). Both extensions below therefore address a node ONLY by the
    // exact id `ext.barechat.semantics` already reported, and take the exact
    // `SemanticsAction` name from that node's own `actions` list.
    developer.registerExtension('ext.barechat.setText', (method, params) async {
      final id = int.tryParse(params['id'] ?? '');
      if (id == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.invalidParams,
          jsonEncode({
            'error':
                'missing/invalid required param "id" '
                '(integer semantics node id, from ext.barechat.semantics or '
                'a captured snapshot)',
          }),
        );
      }
      final text = params['text'];
      if (text is! String) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.invalidParams,
          jsonEncode({'error': 'missing required param "text" (string)'}),
        );
      }
      final owner = _primarySemanticsOwner();
      final root = owner?.rootSemanticsNode;
      if (owner == null || root == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          jsonEncode({'error': 'no semantics tree available'}),
        );
      }
      final target = _findById(root, id);
      if (target == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          jsonEncode({
            'error':
                'no semantics node with id $id in the current '
                'tree (stale id from a previous capture, or it never '
                'existed)',
          }),
        );
      }
      final data = target.getSemanticsData();
      final label = data.attributedLabel.string;
      // A node that does not offer setText is a DIFFERENT failure from a
      // node that does not exist, and they need different fixes -- so this
      // is reported as an error carrying the node's actual action list,
      // never as a silent no-op.
      if (!data.hasAction(SemanticsAction.setText)) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          jsonEncode({
            'error':
                'node $id ("$label") does not expose the setText '
                'action; it is not a text field',
            'actions': SemanticsAction.values
                .where(data.hasAction)
                .map((a) => a.name)
                .toList(),
          }),
        );
      }
      owner.performAction(id, SemanticsAction.setText, text);
      // performAction only ENQUEUES the insertion; the field's controller
      // and its semantics value update once the framework processes it.
      for (var i = 0; i < 3; i++) {
        await WidgetsBinding.instance.endOfFrame;
      }
      return developer.ServiceExtensionResponse.result(
        jsonEncode({
          'setText': text,
          'id': id,
          'label': label,
          'buildId': DevCtl.instance.snapshot()['buildId'],
        }),
      );
    });

    developer.registerExtension('ext.barechat.tap', (method, params) async {
      final id = int.tryParse(params['id'] ?? '');
      if (id == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.invalidParams,
          jsonEncode({
            'error':
                'missing/invalid required param "id" '
                '(integer semantics node id, from ext.barechat.semantics or '
                'a captured snapshot)',
          }),
        );
      }
      // Deliberately NOT defaulted. ext.barechat.scroll requires the exact
      // action name for the same reason: silently substituting a default
      // here would let a caller believe it performed the action it asked
      // for when it performed something else.
      final actionName = params['action'];
      if (actionName is! String || actionName.isEmpty) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.invalidParams,
          jsonEncode({
            'error':
                'missing required param "action" -- the '
                'exact SemanticsAction name from that node\'s "actions" list '
                '(e.g. "tap"); never guessed',
          }),
        );
      }
      final owner = _primarySemanticsOwner();
      final root = owner?.rootSemanticsNode;
      if (owner == null || root == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          jsonEncode({'error': 'no semantics tree available'}),
        );
      }
      final target = _findById(root, id);
      if (target == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          jsonEncode({
            'error':
                'no semantics node with id $id in the current '
                'tree (stale id from a previous capture, or it never '
                'existed)',
          }),
        );
      }
      final data = target.getSemanticsData();
      final label = data.attributedLabel.string;
      final available = SemanticsAction.values
          .where(data.hasAction)
          .map((a) => a.name)
          .toList();
      final parsed = SemanticsAction.values
          .where((a) => a.name == actionName)
          .toList();
      if (parsed.isEmpty) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.invalidParams,
          jsonEncode({
            'error': '"$actionName" is not a SemanticsAction name',
            'validNames': SemanticsAction.values.map((a) => a.name).toList(),
          }),
        );
      }
      final action = parsed.first;
      // Same distinctness as setText: "the node does not offer this action"
      // is reported with the actions it DOES offer, so the caller can see
      // the typo or the wrong node instead of getting silence.
      if (!data.hasAction(action)) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          jsonEncode({
            'error':
                'node $id ("$label") does not offer the $actionName '
                'action; it offers: '
                '${available.isEmpty ? 'none' : available.join(',')}',
            'actions': available,
          }),
        );
      }
      owner.performAction(id, action);
      for (var i = 0; i < 3; i++) {
        await WidgetsBinding.instance.endOfFrame;
      }
      return developer.ServiceExtensionResponse.result(
        jsonEncode({
          'tapped': true,
          'id': id,
          'label': label,
          'action': action.name,
          'buildId': DevCtl.instance.snapshot()['buildId'],
        }),
      );
    });

    developer.registerExtension('ext.barechat.seek', seekExtension);

    bcDebug('devctl', {
      'event': 'vmServiceExtensionsRegistered',
      'extensions': [
        'ext.barechat.state',
        'ext.barechat.semantics',
        'ext.barechat.activate',
        'ext.barechat.scroll',
        'ext.barechat.setText',
        'ext.barechat.tap',
        'ext.barechat.seek',
      ],
    });
  }

  /// For tests only: allow re-registration in a fresh binding.
  @visibleForTesting
  static void resetForTest() {
    _started = false;
    _semanticsHandle?.dispose();
    _semanticsHandle = null;
  }
}
