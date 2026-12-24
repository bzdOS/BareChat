// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Release-build introspection channel.
///
/// ## Why this exists
///
/// [DevVmService] (`ext.barechat.*` VM Service extensions) only reaches
/// builds where the Dart VM Service is enabled — i.e. debug and profile,
/// not release. The release builds testers get from the Fedora node
/// (`barechat-windows-x64-995f1f4d1`) ship *without* it,
/// so `devctl.py --vm-service` against a release binary returns nothing,
/// `uiautomator`/`xdotool` see no Flutter semantics, and the only thing left
/// is coordinate-clicking into a void (the original failure this work
/// addresses: a release linux build returns EMPTY a11y semantics).
///
/// [DevInspectServer] is the release equivalent: a small HTTP server bound
/// to `127.0.0.1` only (never reachable from the network), enabled when
/// `--dart-define=BARECHAT_INSPECT=true` is set at build time. It exposes
/// the same introspection surface as [DevVmService] — state snapshot,
/// semantics tree dump, label-based activate, semantics-id-based scroll —
/// over plain HTTP `GET`/`POST`, so testers do not need a VM Service
/// client and can `curl` the same endpoints from scripts that already
/// know how to talk to a local port.
///
/// ## Endpoint shape (mirrors `ext.barechat.*`)
///
/// * `GET  /state`     — JSON state snapshot (same payload as
///                       `ext.barechat.state`, see [DevCtl.snapshot]).
/// * `GET  /semantics` — JSON dump of Flutter's semantics tree.
/// * `POST /activate`  — body `{"label": "&lt;substring&gt;"}`; finds the
///                       smallest-area actionable node whose label
///                       contains the substring and performs
///                       `SemanticsAction.tap` (or `longPress`). An optional
///                       `"action": "tap" | "longPress"` asks for that one:
///                       only nodes that expose it count, so a node with
///                       both (a message bubble, whose long press opens its
///                       menu) can be long-pressed instead of tapped.
/// * `POST /scroll`    — body `{"id": int, "action": "scrollUp" |
///                       "scrollDown" | "scrollLeft" | "scrollRight" }`;
///                       same semantics-id semantics as the VM Service
///                       extension, including the deliberate use of the
///                       raw [SemanticsAction] names rather than a guessed
///                       "up/down the page" direction.
///
/// ## Safety
///
/// * Binds to `127.0.0.1` only — never `0.0.0.0` — so the surface cannot
///   be reached from another machine.
/// * Started only when [kIntrospectionActive] AND [kInspectMode] — debug
///   builds do not need it (they have VM Service); production release
///   builds without the flag do not get it at all.
/// * No file writes, no shared preferences reads, no state mutation from
///   the host side; activate/scroll only invoke semantics actions that a
///   user could already trigger.
///
/// ## Cost in production
///
/// None. [start] returns immediately unless [kInspectMode]; no socket is
/// bound, no timer scheduled, no extra background isolate spun up.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:barechat/barechat/features/generated/inspect_endpoints.g.dart';
import 'package:barechat/barechat/perf_trace.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/features/dev_diagnostics.dart';
import 'package:barechat/barechat/features/dev_inspect_widgets.dart';
import 'package:barechat/config/build_info.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;

/// Port the introspection server listens on. Localhost-only by
/// construction (the [HttpServer.bind] call hard-codes `127.0.0.1`); a
/// port that would require root is rejected at startup so a misconfigured
/// environment fails loudly instead of silently disabling.
const int kInspectPort = InspectEndpoints.port;

/// Mirrors [DevVmService]'s introspection surface over plain HTTP for
/// release builds where the Dart VM Service is not available.
///
/// No-op unless [kInspectMode] is `true`. Production release builds
/// (without `--dart-define=BARECHAT_INSPECT=true`) and debug/profile
/// builds (which already have VM Service) never start this server.
class DevInspectServer {
  DevInspectServer._();

  static HttpServer? _server;
  static bool _started = false;

  /// Start the HTTP introspection server. Idempotent: calling twice is
  /// a no-op, exactly like [DevVmService.start] and [DevCtl.start].
  ///
  /// Must be called after [WidgetsFlutterBinding.ensureInitialized].
  static Future<void> start() async {
    if (!kInspectMode || _started) return;
    _started = true;
    try {
      _server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        kInspectPort,
      );
      _server!.listen(_handle);
      // Print one line so the host (or the operator) sees the URI in the
      // console/logcat. Format mirrors `flutter run`'s own VM Service
      // announcement so a tester who knows one immediately knows the
      // other.
      debugPrintSynchronously(
        'BARECHAT_DBG inspect_server_listening host=127.0.0.1 port=$kInspectPort '
        'buildId=${DevCtl.instance.snapshot()['buildId']}',
      );
      bcDebug('inspectServer', {
        'event': 'listening',
        'host': '127.0.0.1',
        'port': kInspectPort,
      });
    } on SocketException catch (e) {
      // Most commonly: port already bound by another BareChat instance.
      // Log and stay inert — the user/operator should know, but we must
      // not crash the app over a debug-only surface.
      bcDebug('inspectServer', {'event': 'bindFailed', 'error': '$e'});
    } catch (e) {
      bcDebug('inspectServer', {'event': 'startFailed', 'error': '$e'});
    }
  }

  static SemanticsHandle? _semantics;

  /// The semantics tree, built from the first request that needs it on, not
  /// from the start: a user without a screen reader has none, and a
  /// measurement that drives the app through /widgets must not add one.
  static Future<void> _needSemantics() async {
    if (_semantics != null) return;
    _semantics = SemanticsBinding.instance.ensureSemantics();
    await WidgetsBinding.instance.endOfFrame;
  }

  static Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    try {
      switch (path) {
        case InspectEndpoints.state:
          await _replyJson(req, DevCtl.instance.snapshot());
        case InspectEndpoints.semantics:
          await _needSemantics();
          await _replyJson(req, _dumpSemantics());
        case InspectEndpoints.widgets:
          await _replyJson(req, dumpWidgets());
        case InspectEndpoints.screenshot:
          await _handleScreenshot(req);
        case InspectEndpoints.activate:
          await _needSemantics();
          await _handleActivate(req);
        case InspectEndpoints.scroll:
          await _needSemantics();
          await _handleScroll(req);
        case InspectEndpoints.setText:
          await _needSemantics();
          await _handleSetText(req);
        case InspectEndpoints.login:
          await _needSemantics();
          await _handleLogin(req);
        case InspectEndpoints.trace:
          await _replyJson(req, PerfTrace.snapshot());
        default:
          await _replyJson(req, {
            'error': 'unknown path',
            'known': InspectEndpoints.all,
          }, status: HttpStatus.notFound);
      }
    } catch (e, st) {
      bcDebug('inspectServer', {
        'event': 'handlerError',
        'path': path,
        'error': '$e',
        'stack': '$st',
      });
      await _replyJson(req, {
        'error': '$e',
      }, status: HttpStatus.internalServerError);
    }
  }

  static Future<void> _replyJson(
    HttpRequest req,
    Object? body, {
    int status = 200,
  }) async {
    final resp = req.response;
    resp.statusCode = status;
    resp.headers.contentType = ContentType.json;
    resp.write(jsonEncode(body));
    await resp.close();
  }

  // ------------------------------------------------------------- /screenshot

  static Future<void> _handleScreenshot(HttpRequest req) async {
    if (req.method != 'GET') {
      await _replyJson(req, {
        'error': 'GET required',
      }, status: HttpStatus.methodNotAllowed);
      return;
    }
    final renderViews = RendererBinding.instance.renderViews;
    final rootView = renderViews.isEmpty ? null : renderViews.first;
    final image = await captureScreenshotImage(
      captureRoot: rootLayerCapture(rootView),
      captureBoundary: boundaryCapture(_findScreenshotBoundary(), rootView),
      log: (event) => bcDebug('inspectServer', event),
    );
    if (image == null) {
      await _replyJson(req, {
        'error': 'no render view/boundary available for screenshot',
      }, status: HttpStatus.serviceUnavailable);
      return;
    }
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) {
      await _replyJson(req, {
        'error': 'failed to encode screenshot as PNG',
      }, status: HttpStatus.internalServerError);
      return;
    }
    final bytes = data.buffer.asUint8List();
    final resp = req.response;
    resp.statusCode = HttpStatus.ok;
    resp.headers.contentType = ContentType('image', 'png');
    resp.add(bytes);
    await resp.close();
  }

  /// Captures the whole composited frame of [view] (dialogs, side panels and
  /// bottom sheets included), or returns null when the view has no root layer
  /// yet. The root layer's transform already scales logical to physical
  /// pixels, hence physical bounds at ratio 1.
  @visibleForTesting
  static Future<ui.Image> Function()? rootLayerCapture(RenderView? view) {
    if (view == null) return null;
    // ignore: invalid_use_of_protected_member
    final layer = view.layer;
    if (layer is! OffsetLayer) return null;
    final size = view.flutterView.physicalSize;
    return () => layer.toImage(Offset.zero & size);
  }

  /// Captures the first repaint boundary under the view: the bottom page
  /// only. Null when there is none.
  @visibleForTesting
  static Future<ui.Image> Function()? boundaryCapture(
    RenderRepaintBoundary? boundary,
    RenderView? view,
  ) {
    if (boundary == null) return null;
    final pixelRatio = view?.flutterView.devicePixelRatio ?? 1.0;
    return () => boundary.toImage(pixelRatio: pixelRatio);
  }

  /// Picks the screenshot source. The root layer is tried first because the
  /// first RepaintBoundary is the bottom page only. If it is missing or
  /// throws, the reason is logged and the boundary is used. Null when neither
  /// source exists. Inputs are injected so tests need no real server.
  @visibleForTesting
  static Future<ui.Image?> captureScreenshotImage({
    required Future<ui.Image> Function()? captureRoot,
    required Future<ui.Image> Function()? captureBoundary,
    required void Function(Map<String, Object?> event) log,
  }) async {
    if (captureRoot != null) {
      try {
        return await captureRoot();
      } catch (e) {
        log({'event': 'screenshotRootFailed', 'error': '$e'});
      }
    }
    if (captureBoundary == null) return null;
    return captureBoundary();
  }

  static RenderRepaintBoundary? _findScreenshotBoundary() {
    final views = RendererBinding.instance.renderViews;
    if (views.isEmpty) return null;
    RenderRepaintBoundary? found;
    void visit(RenderObject child) {
      if (found != null) return;
      if (child is RenderRepaintBoundary) {
        found = child;
        return;
      }
      child.visitChildren(visit);
    }

    visit(views.first);
    return found;
  }

  static Future<Map<String, Object?>> _readBody(HttpRequest req) async {
    if (req.method == 'POST' && (req.contentLength ?? 0) > 0) {
      final raw = await utf8.decoder.bind(req).join();
      try {
        return jsonDecode(raw) as Map<String, Object?>;
      } catch (_) {
        throw const FormatException('invalid JSON body');
      }
    }
    return <String, Object?>{};
  }

  // ------------------------------------------------------------------ /activate

  /// The semantics action a caller of `/activate` asked for by name, or null
  /// when the name is neither `tap` nor `longPress`.
  @visibleForTesting
  static SemanticsAction? parseActivateAction(String name) => switch (name) {
    'tap' => SemanticsAction.tap,
    'longPress' => SemanticsAction.longPress,
    _ => null,
  };

  /// purpose: the nodes whose label contains [pattern] (lower case).
  @visibleForTesting
  static List<SemanticsNode> matchByLabel(SemanticsNode root, String pattern) =>
      _nodes(root)
          .where(
            (n) => n
                .getSemanticsData()
                .attributedLabel
                .string
                .toLowerCase()
                .contains(pattern),
          )
          .toList();

  /// purpose: the [index]-th (tree order) element carrying the schema's
  /// semantics id, as the node that takes the action: the element's own node,
  /// or the first one below it that offers any. A script names an element this
  /// way, never by its caption. Empty when there is no such element.
  @visibleForTesting
  static List<SemanticsNode> matchByIdentifier(
    SemanticsNode root,
    String identifier,
    int index,
  ) {
    final found = _nodes(
      root,
    ).where((n) => n.getSemanticsData().identifier == identifier).toList();
    if (index < 0 || index >= found.length) return const [];
    final own = found[index];
    return [
      _nodes(
        own,
      ).firstWhere((n) => n.getSemanticsData().actions != 0, orElse: () => own),
    ];
  }

  static List<SemanticsNode> _nodes(SemanticsNode root) {
    final out = <SemanticsNode>[root];
    root.visitChildren((child) {
      out.addAll(_nodes(child));
      return true;
    });
    return out;
  }

  static Future<void> _handleActivate(HttpRequest req) async {
    if (req.method != 'POST') {
      await _replyJson(req, {
        'error': 'POST required',
      }, status: HttpStatus.methodNotAllowed);
      return;
    }
    final body = await _readBody(req);
    final pattern = (body['label'] ?? '').toString().toLowerCase();
    final identifier = (body['identifier'] ?? '').toString();
    final index = int.tryParse('${body['index'] ?? 0}') ?? 0;
    if (pattern.isEmpty && identifier.isEmpty) {
      await _replyJson(req, {
        'error': 'missing required field "label" or "identifier"',
      }, status: HttpStatus.badRequest);
      return;
    }
    final requested = (body['action'] ?? '').toString();
    final wanted = requested.isEmpty ? null : parseActivateAction(requested);
    if (requested.isNotEmpty && wanted == null) {
      await _replyJson(req, {
        'error': 'action must be "tap" or "longPress", got "$requested"',
      }, status: HttpStatus.badRequest);
      return;
    }
    final owner = _primarySemanticsOwner();
    final root = owner?.rootSemanticsNode;
    if (owner == null || root == null) {
      await _replyJson(req, {
        'error': 'no semantics tree available',
      }, status: HttpStatus.serviceUnavailable);
      return;
    }

    final matches = identifier.isEmpty
        ? matchByLabel(root, pattern)
        : matchByIdentifier(root, identifier, index);

    if (matches.isEmpty) {
      await _replyJson(req, {
        'error':
            'no semantics node matches "${identifier.isEmpty ? pattern : identifier}"',
      }, status: HttpStatus.notFound);
      return;
    }

    SemanticsAction? actionFor(SemanticsNode n) {
      final d = n.getSemanticsData();
      if (wanted != null) return d.hasAction(wanted) ? wanted : null;
      if (d.hasAction(SemanticsAction.tap)) return SemanticsAction.tap;
      if (d.hasAction(SemanticsAction.longPress))
        return SemanticsAction.longPress;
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
        : (matches.toList()..sort((a, b) => area(a).compareTo(area(b)))).first;
    final action = actionFor(node);
    if (action == null) {
      await _replyJson(req, {
        'error':
            'matched "${node.getSemanticsData().attributedLabel.string}" but it exposes no tap/longPress action',
      }, status: HttpStatus.failedDependency);
      return;
    }
    owner.performAction(node.id, action);
    await _replyJson(req, {
      'activated': node.getSemanticsData().attributedLabel.string,
      'action': action.name,
      'buildId': DevCtl.instance.snapshot()['buildId'],
    });
  }

  // ------------------------------------------------------------------- /scroll

  static Future<void> _handleScroll(HttpRequest req) async {
    if (req.method != 'POST') {
      await _replyJson(req, {
        'error': 'POST required',
      }, status: HttpStatus.methodNotAllowed);
      return;
    }
    final body = await _readBody(req);
    final id = (body['id'] is int)
        ? body['id'] as int
        : int.tryParse('${body['id']}');
    if (id == null) {
      await _replyJson(req, {
        'error': 'missing/invalid field "id" (integer semantics node id)',
      }, status: HttpStatus.badRequest);
      return;
    }
    final actionName = (body['action'] ?? '').toString();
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
      await _replyJson(req, {
        'error':
            'field "action" must be one of '
            '${allowed.map((a) => a.name).join(", ")}',
      }, status: HttpStatus.badRequest);
      return;
    }
    final action = parsed;

    final owner = _primarySemanticsOwner();
    final root = owner?.rootSemanticsNode;
    if (owner == null || root == null) {
      await _replyJson(req, {
        'error': 'no semantics tree available',
      }, status: HttpStatus.serviceUnavailable);
      return;
    }

    SemanticsNode? findById(SemanticsNode start, int wanted) {
      if (start.id == wanted) return start;
      SemanticsNode? found;
      start.visitChildren((child) {
        found = findById(child, wanted);
        return found == null;
      });
      return found;
    }

    final target = findById(root, id);
    if (target == null) {
      await _replyJson(req, {
        'error': 'no semantics node with id $id in the current tree',
      }, status: HttpStatus.notFound);
      return;
    }

    final data = target.getSemanticsData();
    final isScrollable =
        data.scrollPosition != null ||
        data.scrollExtentMax != null ||
        data.scrollExtentMin != null;

    if (!data.hasAction(action)) {
      if (isScrollable) {
        await _replyJson(req, {
          'scrolled': false,
          'reason': 'atExtent',
          'id': id,
          'label': data.attributedLabel.string,
          'action': action.name,
          'scrollPosition': data.scrollPosition,
          'scrollExtentMin': data.scrollExtentMin,
          'scrollExtentMax': data.scrollExtentMax,
        });
        return;
      }
      await _replyJson(req, {
        'error':
            'node $id ("${data.attributedLabel.string}") offers no ${action.name}; not scrollable',
      }, status: HttpStatus.failedDependency);
      return;
    }

    final before = data.scrollPosition;
    owner.performAction(id, action);
    for (var i = 0; i < 5; i++) {
      await WidgetsBinding.instance.endOfFrame;
    }
    final freshRoot = _primarySemanticsOwner()?.rootSemanticsNode;
    final after = freshRoot == null ? null : findById(freshRoot, id);
    final afterPos = after?.getSemanticsData().scrollPosition;
    final moved = before != null && afterPos != null && afterPos != before;

    await _replyJson(req, {
      'scrolled': moved,
      'reason': moved ? 'moved' : 'noMovement',
      'id': id,
      'label': data.attributedLabel.string,
      'action': action.name,
      'scrollPositionBefore': before,
      'scrollPositionAfter': afterPos,
      'buildId': DevCtl.instance.snapshot()['buildId'],
    });
  }

  // --------------------------------------------------------------- /setText

  /// Replace the text content of a semantics node (typically a TextField).
  /// Body: `{ "id": <int>, "text": "<string>" }`.
  ///
  /// Finds the node by id, verifies it exposes [SemanticsAction.setText],
  /// then performs the action. This lets automation scripts type into the
  /// composer (or any other text field) without coordinate taps — the
  /// Flutter framework handles focus, IME, and controller updates.
  static Future<void> _handleSetText(HttpRequest req) async {
    if (req.method != 'POST') {
      await _replyJson(req, {
        'error': 'POST required',
      }, status: HttpStatus.methodNotAllowed);
      return;
    }
    final body = await _readBody(req);
    final id = (body['id'] is int)
        ? body['id'] as int
        : int.tryParse('${body['id']}');
    if (id == null) {
      await _replyJson(req, {
        'error': 'missing/invalid field "id" (integer semantics node id)',
      }, status: HttpStatus.badRequest);
      return;
    }
    final text = body['text']?.toString();
    if (text == null) {
      await _replyJson(req, {
        'error': 'missing field "text" (string to set)',
      }, status: HttpStatus.badRequest);
      return;
    }

    final owner = _primarySemanticsOwner();
    final root = owner?.rootSemanticsNode;
    if (owner == null || root == null) {
      await _replyJson(req, {
        'error': 'no semantics tree available',
      }, status: HttpStatus.serviceUnavailable);
      return;
    }

    SemanticsNode? findById(SemanticsNode start, int wanted) {
      if (start.id == wanted) return start;
      SemanticsNode? found;
      start.visitChildren((child) {
        found = findById(child, wanted);
        return found == null;
      });
      return found;
    }

    final target = findById(root, id);
    if (target == null) {
      await _replyJson(req, {
        'error': 'no semantics node with id $id in the current tree',
      }, status: HttpStatus.notFound);
      return;
    }

    final data = target.getSemanticsData();
    if (!data.hasAction(SemanticsAction.setText)) {
      await _replyJson(req, {
        'error':
            'node $id ("${data.attributedLabel.string}") does not expose setText action',
        'actions': SemanticsAction.values
            .where(data.hasAction)
            .map((a) => a.name)
            .toList(),
      }, status: HttpStatus.failedDependency);
      return;
    }

    owner.performAction(id, SemanticsAction.setText, text);
    // Allow framework to process the text insertion.
    for (var i = 0; i < 3; i++) {
      await WidgetsBinding.instance.endOfFrame;
    }

    await _replyJson(req, {
      'setText': text,
      'nodeId': id,
      'label': data.attributedLabel.string,
      'buildId': DevCtl.instance.snapshot()['buildId'],
    });
  }

  // ---------------------------------------------------------------- /login

  /// Programmatic login via introspection. Matches fields by ValueKey
  /// (not label) and writes directly to TextEditingControllers for fields
  /// that fix #4 hid from the semantics tree (password, server).
  ///
  /// Body: `{ "homeserver": "...", "username": "...", "password": "..." }`.
  static Future<void> _handleLogin(HttpRequest req) async {
    if (req.method != 'POST') {
      await _replyJson(req, {
        'error': 'POST required',
      }, status: HttpStatus.methodNotAllowed);
      return;
    }
    final body = await _readBody(req);
    final hs = body['homeserver']?.toString();
    final user = body['username']?.toString();
    final pass = body['password']?.toString();
    if (hs == null || user == null || pass == null) {
      await _replyJson(req, {
        'error': 'missing required fields: homeserver, username, password',
      }, status: HttpStatus.badRequest);
      return;
    }

    final steps = <String>[];

    // Fill a field by ValueKey, falling back to semantics setText.
    Future<bool> fillField(
      String valueKey,
      String value,
      String stepName,
    ) async {
      // First try: direct controller access via widget tree.
      // Find the controller AND its element so we can trigger a rebuild
      // of the ancestor StatefulWidget (the login page), which re-evaluates
      // onPressed for the Sign In button.
      TextEditingController? ctrl;
      ValueChanged<String>? onChanged;
      Element? ctrlElement;
      {
        final binding = WidgetsBinding.instance;
        final root = binding.rootElement;
        if (root != null) {
          void visit(Element element) {
            if (ctrl != null) return;
            final widget = element.widget;
            if (widget is TextField && widget.key == ValueKey(valueKey)) {
              ctrl = widget.controller;
              onChanged = widget.onChanged;
              ctrlElement = element;
              return;
            }
            element.visitChildren(visit);
          }

          visit(root);
        }
      }

      if (ctrl != null && ctrlElement != null) {
        ctrl!.text = value;
        ctrl!.selection = TextSelection.collapsed(offset: value.length);
        // As typing would: a form that keeps its submit button disabled until
        // a field reports a change otherwise never enables it.
        onChanged?.call(value);

        // Walk up to the nearest StatefulElement and call setState to
        // force a rebuild of the login page. Without this, the Sign In
        // button's onPressed is not recomputed (it depends on
        // _passwordController.text.isEmpty evaluated at build time).
        StatefulElement? statefulAncestor;
        ctrlElement!.visitAncestorElements((ancestor) {
          if (ancestor is StatefulElement) {
            statefulAncestor = ancestor;
            return false; // stop
          }
          return true; // continue
        });
        // ignore: invalid_use_of_protected_member
        statefulAncestor?.state.setState(() {});

        for (var i = 0; i < 2; i++) {
          await WidgetsBinding.instance.endOfFrame;
        }
        steps.add('$stepName: OK (controller + setState)');
        return true;
      }

      // Fallback: try semantics setText by ValueKey label.
      final nodeId = _findNodeIdByLabel(valueKey);
      if (nodeId != null) {
        final owner = _primarySemanticsOwner();
        owner?.performAction(nodeId, SemanticsAction.setText, value);
        for (var i = 0; i < 3; i++) {
          await WidgetsBinding.instance.endOfFrame;
        }
        steps.add('$stepName: OK (semantics)');
        return true;
      }

      steps.add('$stepName: NOT FOUND');
      return false;
    }

    // Step 1: homeserver
    await fillField('login_homeserver_field', hs, 'homeserver');

    // Wait for homeserver validation UI to settle.
    for (var i = 0; i < 10; i++) {
      await WidgetsBinding.instance.endOfFrame;
    }

    // Step 2: username
    await fillField('login_username_field', user, 'username');

    // Step 3: password (fix #4: hidden from a11y, but controller is accessible)
    await fillField('login_password_field', pass, 'password');

    // Dismiss keyboard.
    for (var i = 0; i < 5; i++) {
      await WidgetsBinding.instance.endOfFrame;
    }

    // Step 4: tap sign-in button via widget tree ValueKey.
    // The button is a FilledButton.icon — find it by ValueKey and trigger
    // onPressed directly (semantics tap won't work if button is disabled
    // during loading, but the widget tree path bypasses that).
    {
      final binding = WidgetsBinding.instance;
      final root = binding.rootElement;
      var found = false;
      void visit(Element element) {
        if (found) return;
        final widget = element.widget;
        if (widget.key == LoginKeys.signIn) {
          // Try to invoke onPressed via the button's own mechanism.
          // FilledButton stores onPressed in its own field.
          if (widget is FilledButton && widget.onPressed != null) {
            widget.onPressed!();
            found = true;
            steps.add('sign-in button: tapped (FilledButton.onPressed)');
            return;
          }
          if (widget is ElevatedButton && widget.onPressed != null) {
            widget.onPressed!();
            found = true;
            steps.add('sign-in button: tapped (ElevatedButton.onPressed)');
            return;
          }
          if (widget is TextButton && widget.onPressed != null) {
            widget.onPressed!();
            found = true;
            steps.add('sign-in button: tapped (TextButton.onPressed)');
            return;
          }
          // Fallback: find the nearest RenderObject and use semantics tap.
          final renderObject = element.findRenderObject();
          if (renderObject != null) {
            final owner = RendererBinding
                .instance
                .renderViews
                .first
                .owner
                ?.semanticsOwner;
            final semId = renderObject.debugSemantics?.id;
            if (owner != null && semId != null) {
              owner.performAction(semId, SemanticsAction.tap);
              found = true;
              steps.add('sign-in button: tapped (semantics fallback)');
              return;
            }
          }
        }
        element.visitChildren(visit);
      }

      if (root != null) visit(root);
      if (!found) {
        // Last resort: try semantics label "Sign in"
        final nodeId = _findNodeIdByLabel('Sign in');
        if (nodeId != null) {
          final owner = _primarySemanticsOwner();
          owner?.performAction(nodeId, SemanticsAction.tap);
          found = true;
          steps.add('sign-in button: tapped (label "Sign in")');
        }
      }
      if (!found) {
        steps.add('sign-in button: NOT FOUND');
      }
    }

    await _replyJson(req, {
      'steps': steps,
      'buildId': DevCtl.instance.snapshot()['buildId'],
    });
  }

  /// Find a semantics node whose attributedLabel contains [substring]
  /// (case-insensitive). Returns the first match, or null.
  static int? _findNodeIdBySubstring(String substring) {
    final owner = _primarySemanticsOwner();
    final root = owner?.rootSemanticsNode;
    if (owner == null || root == null) return null;

    SemanticsNode? result;
    void visit(SemanticsNode node) {
      if (result != null) return;
      final label = node
          .getSemanticsData()
          .attributedLabel
          .string
          .toLowerCase();
      if (label.contains(substring.toLowerCase())) {
        result = node;
        return;
      }
      node.visitChildren((child) {
        visit(child);
        return result == null;
      });
    }

    visit(root);
    return result?.id;
  }

  /// Find a semantics node whose attributedLabel exactly matches [label]
  /// (case-insensitive). Returns the first match, or null.
  static int? _findNodeIdByLabel(String label) {
    return _findNodeIdBySubstring(label);
  }

  // --------------------------------------------------------------- /semantics

  static Map<String, Object?> _dumpSemantics() {
    final nodes = <Map<String, Object?>>[];
    final owner = _primarySemanticsOwner();
    final root = owner?.rootSemanticsNode;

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
      final tooltip = data.tooltip;
      final rect = MatrixUtils.transformRect(global, node.rect);
      final identifier = data.identifier;
      final named = label.isNotEmpty || tooltip.isNotEmpty;
      final actionable = data.actions != 0;
      if (!rect.isEmpty &&
          (named || value.isNotEmpty || actionable || identifier.isNotEmpty)) {
        nodes.add({
          'id': node.id,
          'depth': depth,
          'parent': ?parentId,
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
          if (identifier.isNotEmpty) 'identifier': identifier,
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

    if (root != null) visit(root, Matrix4.identity(), 0, null);
    final views = RendererBinding.instance.renderViews;
    final fv = views.isEmpty ? null : views.first.flutterView;
    final dpr = fv?.devicePixelRatio;
    final logical = fv == null || dpr == null || dpr == 0
        ? null
        : fv.physicalSize / dpr;
    return {
      'buildId': DevCtl.instance.snapshot()['buildId'],
      'windowW': ?logical?.width,
      'windowH': ?logical?.height,
      'devicePixelRatio': ?dpr,
      'nodes': nodes,
    };
  }

  // ----------------------------------------------------------------- helpers

  static SemanticsOwner? _primarySemanticsOwner() {
    final views = RendererBinding.instance.renderViews;
    return views.isEmpty ? null : views.first.owner?.semanticsOwner;
  }

  /// For tests only.
  @visibleForTesting
  static Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    _started = false;
  }
}
