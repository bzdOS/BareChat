// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_DEEP_LINKS
/// purpose: Handle custom URI scheme (im.barechat://chat/`<roomId>`) so
///   rooms can be opened from outside the app (FC #427).
// END_DEEP_LINKS
import 'dart:async';
import 'dart:io' show Platform;
import 'package:barechat/barechat/features/sso_attempt.dart';
import 'package:app_links/app_links.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter/foundation.dart';
import 'package:gtk/gtk.dart';

/// Extracts the room id — and, if the link named one, the event id — from
/// a deep/permalink URI. Handles `im.barechat://chat/<roomId>` (no event id
/// concept in this app's own scheme) and matrix.to/`matrix:` permalinks
/// (`.../#/<roomId>` or `.../#/<roomId>/<eventId>`, the latter's trailing
/// `?via=<server>` — allowed by the permalink spec — stripped since it's
/// not part of the event id itself).
///
/// A top-level pure function (moved out of [DeepLinkHandler], which it
/// doesn't need any instance state from) specifically so it's directly
/// unit-testable — [DeepLinkHandler] itself has no existing test coverage
/// at all, since driving it end-to-end needs the app_links plugin's own
/// platform channel, which nothing in this test suite mocks yet. See
/// test/barechat/deep_links_test.dart, and message_bubble.dart's
/// `matrixToTarget` for the near-identical in-app-tap counterpart of this
/// same parsing.
({String roomId, String? eventId})? targetFromUri(Uri? uri) {
  if (uri == null) return null;
  if (uri.scheme == 'im.barechat' && uri.host == 'chat') {
    final path = uri.path;
    if (path.isNotEmpty) {
      return (
        roomId: Uri.decodeComponent(
          path.startsWith('/') ? path.substring(1) : path,
        ),
        eventId: null,
      );
    }
  }
  if (uri.scheme == 'matrix' ||
      (uri.scheme == 'https' && uri.host == 'matrix.to')) {
    // matrix.to/#/<roomId> or matrix:<roomId> forms
    final frag = uri.fragment;
    if (frag.startsWith('/')) {
      final parts = frag.split('/');
      if (parts.length >= 2 && parts[1].isNotEmpty) {
        String? eventId;
        if (parts.length > 2 && parts[2].isNotEmpty) {
          final stripped = parts[2].split('?').first;
          if (stripped.isNotEmpty) eventId = stripped;
        }
        // Decoded, because the id in a link is text that was encoded when it
        // was written: `#` is legal inside a fragment, so a link typed by hand
        // arrives as the three characters %23 — and those would travel on as
        // part of the room's name, asking the server about a room called
        // "!a%23b:c" instead of "!a#b:c". Decoding here is also idempotent for
        // a link that already carries the id decoded.
        return (roomId: Uri.decodeComponent(parts[1]), eventId: eventId);
      }
    }
  }
  return null;
}

/// Whether [value] is a link into this app: its own scheme or `matrix:`.
/// [DeepLinkHandler] alone reads those. The answer to a sign-in is one of them
/// and carries its key, so none is shared, routed, shown or logged.
bool isAppLink(String value) {
  final link = value.trim().toLowerCase();
  return (link.startsWith('im.barechat:') || link.startsWith('matrix:')) &&
      !link.contains(RegExp(r'\s'));
}

class DeepLinkHandler {
  DeepLinkHandler._();
  static final DeepLinkHandler instance = DeepLinkHandler._();

  final AppLinks _appLinks = AppLinks();
  StreamSubscription<Uri>? _sub;
  // REQ-PLAT-022: the Linux-only counterpart of [_sub], covering the one
  // path app_links/app_links_linux never delivers on this platform. A
  // second `barechat <uri>` launch is forwarded to this (the primary)
  // process over D-Bus as GApplication's "open" signal (REQ-PLAT-006's
  // linux/my_application.cc `my_application_open`), which the `gtk` pub
  // package's own native plugin (gtk-2.2.0/linux/gtk_plugin.cc)
  // auto-forwards to Dart as the `gtk/application` channel's "open" method —
  // but app_links_linux's own `GtkApplicationNotifier` only ever registers
  // `addCommandLineListener` (app_links_linux-1.0.3/lib/
  // app_links_linux.dart:23-30), never `addOpenListener`, so that forwarded
  // URI otherwise reaches Dart and is silently dropped. This app's own
  // second `GtkApplicationNotifier` instance below listens for exactly that
  // method instead — see [start]'s use of it below for why constructing it
  // there (after `_appLinks.uriLinkStream` is first accessed) is
  // deliberate, not incidental.
  GtkApplicationNotifier? _gtkNotifier;
  String? _pendingRoomId;
  // REQ-MISC-005 (FC #154): the event id half of a pending
  // matrix.to/matrix: link captured before login — see _pendingRoomId's
  // own doc, this just travels alongside it.
  String? _pendingEventId;
  final bool _navigating = false;

  /// REQ-AUTH-001/009/017/020: `im.barechat://login-callback` is the SSO/CAS
  /// redirect target BareChatBackend().getSsoUrl() is called with (see
  /// lib/barechat/ui/login.dart) — a separate broadcast stream (rather than
  /// folding it into [navigate]) because, unlike a room link, the login
  /// screen needs to *subscribe while mounted* and act on it directly
  /// (exchange the `loginToken` for a session), not navigate anywhere by
  /// room id. Registered on Android via a second `im.barechat` intent-filter
  /// (android/app/src/main/AndroidManifest.xml — Android intent-filters
  /// match the exact scheme+host, unlike iOS's scheme-only
  /// CFBundleURLSchemes) alongside the existing `.../chat/<roomId>` one.
  final _ssoCallbackController = StreamController<Uri>.broadcast();
  Stream<Uri> get ssoCallbacks => _ssoCallbackController.stream;

  @visibleForTesting
  void debugDeliverSsoCallback(Uri uri) => _deliverSsoCallback(uri);

  /// Opens a sign-in screen over a signed-in app, for an answer to the adding
  /// of an account that arrived with no such screen.
  void Function()? resumeSignIn;
  Uri? _unheardSsoCallback;

  /// The answer that arrived before anything listened, once.
  Uri? takeUnheardSsoCallback() {
    final uri = _unheardSsoCallback;
    _unheardSsoCallback = null;
    return uri;
  }

  /// A link that started the app arrives before the sign-in screen exists, so
  /// it is kept for that screen.
  Future<void> _deliverSsoCallback(Uri uri) async {
    if (_ssoCallbackController.hasListener) {
      _ssoCallbackController.add(uri);
      return;
    }
    if (!_isLoggedIn) {
      _unheardSsoCallback = uri;
    } else if (await SsoAttempt.pending()) {
      _unheardSsoCallback = uri;
      resumeSignIn?.call();
    }
  }

  bool _isSsoCallback(Uri uri) =>
      uri.scheme == 'im.barechat' && uri.host == 'login-callback';

  /// Call after the main app (App/GoRouter) is mounted. Honors a room id
  /// captured before login, then keeps listening for new links.
  ///
  /// REQ-MISC-005 (FC #154): [navigate]'s optional second argument is the
  /// event id from a matrix.to/matrix: link that named one — e.g.
  /// `matrix.to/#/<roomId>/<eventId>` — so main.dart's `navigateToRoom` can
  /// land the room on that specific event, same as message_bubble.dart's
  /// in-app `_openUrl` already does for a tapped link.
  void start(void Function(String roomId, [String? eventId]) navigate) {
    if (_sub != null) return;
    // Accessing `_appLinks.uriLinkStream` here (before the Linux-only
    // GtkApplicationNotifier below is constructed) matters: on Linux,
    // app_links_linux's own `_init()` — which constructs its own
    // GtkApplicationNotifier and registers it as the `gtk/application`
    // channel's method-call handler — runs lazily on first access to this
    // getter. Flutter's MethodChannel only supports one handler per channel
    // name at a time (the last `setMethodCallHandler` call wins), so
    // deliberately triggering that registration first, then constructing
    // our own GtkApplicationNotifier after it (see below), makes ours the
    // one actually receiving messages. This is safe, not merely
    // convenient: app_links_linux's handler only ever acts on the
    // "command-line" method, which this app's own
    // linux/my_application.cc (REQ-PLAT-006) never triggers in the first
    // place (its `local_command_line` override always resolves to either
    // `g_application_activate()` or `g_application_open()`, never falling
    // through to GIO's default "command-line" signal machinery), so no
    // real capability is lost by superseding it.
    _sub = _appLinks.uriLinkStream.listen(
      (uri) {
        // This is also where a deep link forwarded from a second
        // `barechat.exe` launch (windows/runner/main.cpp's SendAppLink call,
        // via app_links_plugin.dll's WM_COPYDATA handling) surfaces once it
        // reaches Dart — [_forwardLiveUri]'s own BARECHAT_DEBUG_OPEN_DART print
        // below is what proved that live during REQ-PLAT-006 Windows
        // verification, superseding an earlier draft of that print that lived
        // inline here before this method was extracted.
        _forwardLiveUri(uri, navigate);
      },
      onError: (Object e) {
        // Ignore malformed links.
      },
    );

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.linux) {
      _gtkNotifier = GtkApplicationNotifier()
        ..addOpenListener((files, hint) {
          if (files.isEmpty) return;
          final uri = Uri.tryParse(files.first);
          // Mirrors linux/my_application.cc's own BARECHAT_DEBUG_OPEN
          // diagnostic (REQ-PLAT-006) one hop further down the same path —
          // permanently present but off-by-default, so a future pass can
          // isolate "did the native 'open' signal fire" from "did Dart's
          // listener for it fire" the same way this pass needed to.
          if (Platform.environment['BARECHAT_DEBUG_OPEN'] != null) {
            debugPrintSynchronously(
              'BARECHAT_DEBUG_OPEN_DART: gtk open listener received '
              '${uri != null && _isSsoCallback(uri) ? 'a sign-in answer' : files.first}'
              '${uri == null ? ' (unparseable as a Uri)' : ''}',
            );
          }
          if (uri != null) _forwardLiveUri(uri, navigate);
        });
    }

    if (!_navigating) {
      _appLinks
          .getInitialLink()
          .then((uri) {
            if (uri != null && _isSsoCallback(uri)) {
              _deliverSsoCallback(uri);
              return;
            }
            final target = uri == null ? null : targetFromUri(uri);
            if (target == null) return;
            if (!_navigating && _isLoggedIn) {
              navigate(target.roomId, target.eventId);
            } else {
              _pendingRoomId = target.roomId;
              _pendingEventId = target.eventId;
            }
          })
          .catchError((Object e) {
            debugPrint('DeepLinkHandler: getInitialLink failed: $e');
          });
    }
  }

  /// Shared by both live-arrival sources (`_appLinks.uriLinkStream` and, on
  /// Linux, [_gtkNotifier]'s open listener): the app is already running by
  /// the time either fires, so — unlike `start`'s own
  /// `_appLinks.getInitialLink()` cold-start branch below — there is no
  /// "not logged in yet" pending case to handle here; navigate immediately,
  /// same as this app already did for `uriLinkStream` before the Linux path
  /// existed.
  void _forwardLiveUri(
    Uri uri,
    void Function(String roomId, [String? eventId]) navigate,
  ) {
    if (_isSsoCallback(uri)) {
      _deliverSsoCallback(uri);
      return;
    }
    final target = targetFromUri(uri);
    if (Platform.environment['BARECHAT_DEBUG_OPEN'] != null) {
      debugPrintSynchronously(
        'BARECHAT_DEBUG_OPEN_DART: targetFromUri($uri) = '
        '${target == null ? 'null' : 'roomId=${target.roomId} eventId=${target.eventId}'}',
      );
    }
    if (target != null) navigate(target.roomId, target.eventId);
  }

  bool get _isLoggedIn => BareChatBackend().isLoggedIn;

  /// After login completes, honor any link that arrived earlier.
  void onLoggedIn(void Function(String roomId, [String? eventId]) navigate) {
    if (_pendingRoomId != null) {
      final id = _pendingRoomId!;
      final eventId = _pendingEventId;
      _pendingRoomId = null;
      _pendingEventId = null;
      if (!_navigating) navigate(id, eventId);
    }
  }

  void dispose() {
    _sub?.cancel();
    _sub = null;
    _gtkNotifier?.dispose();
    _gtkNotifier = null;
    _ssoCallbackController.close();
  }
}
