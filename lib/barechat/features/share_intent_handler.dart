// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: Receives files/text shared into BareChat from the OS share
/// sheet (REQ-MEDIA-020/041, issues #1742/#971/#559/#1485) and surfaces
/// them so the app can show a room picker instead of silently defaulting
/// to whatever room was last open.
///
/// Wraps `receive_sharing_intent`, which handles both platforms' native
/// share-target plumbing:
///  - Android: the intent-filters already declared on `.MainActivity` in
///    AndroidManifest.xml (`ACTION_SEND`/`ACTION_SEND_MULTIPLE`) are picked
///    up automatically once this plugin is registered — Flutter's own
///    `FlutterFragmentActivity.onNewIntent()` (MainActivity's superclass)
///    already forwards to every registered plugin's `NewIntentListener`,
///    so no MainActivity.kt changes were needed for this.
///  - iOS: `ios/BareChat Share/ShareViewController.swift` already
///    subclasses `RSIShareViewController` and the app+extension already
///    share the `group.im.barechat.app` App Group (both `.entitlements`
///    files already declare it) that the plugin uses to hand data from the
///    (separate-process, separate-sandbox) share extension back to the
///    main app.
import 'dart:io' show Platform;

import 'package:barechat/barechat/features/deep_links.dart';
import 'package:barechat/barechat/features/incoming_share.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

export 'package:receive_sharing_intent/receive_sharing_intent.dart'
    show SharedMediaFile, SharedMediaType;

class ShareIntentHandler {
  ShareIntentHandler._();

  /// Whether `receive_sharing_intent` has a native implementation here.
  ///
  /// The package's own pubspec declares exactly two platforms — `android` and
  /// `ios` — so on the three desktop targets there is no plugin registered at
  /// all. Callers must consult this before SUBSCRIBING to [onShare], because
  /// the stream's failure is not catchable where you would expect:
  /// [onShare]'s own `try`/`catch` guards the `getMediaStream()` CALL, which
  /// succeeds and hands back a perfectly good Stream. The
  /// `MissingPluginException` only happens later, when something listens and
  /// `EventChannel.receiveBroadcastStream`'s `onListen` invokes `listen` over
  /// the channel. Flutter reports that through `FlutterError.reportError`, not
  /// through the subscription's `onError`, so neither this class's `catch` nor
  /// an `onError:` at the call site can suppress it.
  ///
  /// Observed for real, not reasoned about: a release Linux build launched on
  /// 2026-08-27 printed `MissingPluginException(No implementation found for
  /// method listen on channel receive_sharing_intent/events-media)` with a
  /// stack through `EventChannel.receiveBroadcastStream.<anonymous closure>`,
  /// at startup, despite `main.dart` already passing an `onError`.
  ///
  /// Deliberately NOT applied inside [consumeInitialShare]/[onShare]
  /// themselves: `dart:io`'s `Platform` is a real OS check that tests cannot
  /// fake (the same reasoning `fold_state.dart` records), and
  /// `test/barechat/share_intent_handler_test.dart` drives both methods
  /// against the plugin's mock implementation on Linux. Guarding inside would
  /// have made those tests assert nothing while still passing. The predicate
  /// lives here because it is a fact about this wrapper's dependency; the
  /// decision to subscribe belongs to the caller. Shape follows
  /// `gallery_integration.dart`'s `isSupported`.
  static bool get isSupported =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  /// What was handed over, links into the app aside: see [isAppLink].
  static List<SharedMediaFile> _shares(List<SharedMediaFile> files) => [
    for (final file in files)
      if (!isAppLink(file.path)) file,
  ];

  /// The share that launched the app (cold start via the share sheet), if
  /// any. Calls `reset()` after reading so the same share isn't replayed on
  /// the next app start. Returns an empty list (never throws) on any
  /// platform-channel failure — e.g. this app running somewhere the plugin
  /// has no native implementation registered (desktop/web).
  static Future<List<SharedMediaFile>> consumeInitialShare() async {
    try {
      final media = await ReceiveSharingIntent.instance.getInitialMedia();
      // Snapshot before reset(): at least the plugin's own @visibleForTesting
      // mock implementation returns its internal list by reference and
      // reset() clears that same list in place, which would otherwise wipe
      // out the very result this method is about to return.
      final snapshot = List<SharedMediaFile>.from(media);
      if (snapshot.isNotEmpty) {
        await ReceiveSharingIntent.instance.reset();
        await holdShare(snapshot);
      }
      return _shares(snapshot);
    } catch (_) {
      return [];
    }
  }

  /// Shares that arrive while the app is already running (the share sheet
  /// hands off to an already-open BareChat instance).
  static Stream<List<SharedMediaFile>> get onShare {
    try {
      return ReceiveSharingIntent.instance.getMediaStream().asyncMap((
        files,
      ) async {
        await holdShare(files);
        return _shares(files);
      });
    } catch (_) {
      return const Stream.empty();
    }
  }
}
