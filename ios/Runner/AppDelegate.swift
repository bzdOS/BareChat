// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import UIKit
import Flutter

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  // REQ-THEME-017 (#2453): iOS has no FLAG_SECURE-style "hide from
  // switcher" flag, so apps that want this cover their content with a
  // blur right as the OS is about to snapshot them for the app switcher
  // (applicationWillResignActive fires just before that snapshot) and
  // remove it once foregrounded again. Gated on the same "Hide app content
  // in recents" setting Android's FLAG_SECURE uses — shared_preferences
  // backs onto UserDefaults with a "flutter." key prefix on iOS, so this
  // reads the persisted Dart-side value directly with no channel needed.
  private var privacyOverlay: UIView?

  private var hideRecentsPreviewEnabled: Bool {
    let defaults = UserDefaults.standard
    let key = "flutter.hideRecentsPreview"
    // Mirrors settings.xml's default="true" when nothing has been
    // persisted yet (first launch, before AppState.init() runs).
    return defaults.object(forKey: key) != nil ? defaults.bool(forKey: key) : true
  }

  private var activeWindow: UIWindow? {
    UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first(where: { $0.isKeyWindow }) ??
      UIApplication.shared.connectedScenes
        .compactMap { ($0 as? UIWindowScene)?.windows.first }
        .first
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // From https://pub.dev/packages/flutter_local_notifications#-ios-setup
    UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate  }

  override func applicationWillResignActive(_ application: UIApplication) {
    super.applicationWillResignActive(application)
    guard hideRecentsPreviewEnabled, let window = activeWindow, privacyOverlay == nil else { return }
    let blur = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
    blur.frame = window.bounds
    blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    window.addSubview(blur)
    privacyOverlay = blur
  }

  override func applicationDidBecomeActive(_ application: UIApplication) {
    super.applicationDidBecomeActive(application)
    privacyOverlay?.removeFromSuperview()
    privacyOverlay = nil
  }
}
