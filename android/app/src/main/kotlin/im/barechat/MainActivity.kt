// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
package im.barechat

import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.embedding.engine.renderer.FlutterUiDisplayListener
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

import android.content.Context
import android.content.pm.ApplicationInfo
import android.util.Log
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.PowerManager
import android.view.WindowManager
import android.view.ViewConfiguration
import android.view.inputmethod.InputMethodManager
import androidx.core.app.Person
import androidx.core.content.LocusIdCompat
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import androidx.core.util.Consumer
import androidx.window.java.layout.WindowInfoTrackerCallbackAdapter
import androidx.window.layout.FoldingFeature
import androidx.window.layout.WindowInfoTracker
import androidx.window.layout.WindowLayoutInfo
import java.util.concurrent.Executor

// android.content.pm.ShortcutInfo.SHORTCUT_CATEGORY_CONVERSATION's value
// (API 25+) — this compat lib version (androidx.core 1.17.0) doesn't
// re-expose that constant on ShortcutInfoCompat itself, and referencing the
// framework class directly here (at this app's minSdk 24) would risk
// classloading it on a device too old to have it. `setCategories()` just
// takes a plain string that `ShortcutInfoCompat.toShortcutInfo()` passes
// straight through to the real `ShortcutInfo.Builder.setCategories`
// (confirmed by decompiling the compat class), so the literal value works
// identically without that risk.
private const val SHORTCUT_CATEGORY_CONVERSATION = "android.shortcut.conversation"

class MainActivity : FlutterFragmentActivity() {

    // REQ-THEME-017 (#2453): "Hide app content in recents" setting — the
    // Dart side toggles FLAG_SECURE through this channel, which also
    // blocks screenshots/screen recording as a side effect (there is no
    // Android API to hide from the app switcher without also doing that).
    private val securityChannelName = "im.barechat/security"

    // REQ-PLAT-028: "screen off near the ear during a voice call" — the
    // Dart side (lib/barechat/features/proximity_wake_lock.dart, driven by
    // CallUseCase/BCCallScreen) acquires/releases a real
    // PROXIMITY_SCREEN_OFF_WAKE_LOCK through this channel for the duration
    // of an earpiece-routed voice call, rather than this app reading the
    // raw proximity sensor and dimming the screen itself (the old,
    // deprecated, unreliable pattern) — the wake lock lets the OS own the
    // sensor and do this consistently across devices.
    private val proximityChannelName = "im.barechat/proximity"
    private var proximityWakeLock: PowerManager.WakeLock? = null

    // REQ-PLAT-031: publishes/removes the dynamic, long-lived "conversation"
    // shortcut Android's NotificationManager requires (in addition to a
    // notification's own `shortcutId`, set on the Dart side in
    // sync_usecase.dart's `_showRoomNotification`) before it will actually
    // *offer* bubbling/Priority Conversation treatment for a room's
    // notifications. See lib/barechat/features/conversation_shortcuts.dart
    // for the Dart-side wrapper this channel backs.
    private val shortcutsChannelName = "im.barechat/shortcuts"

    // REQ-PLAT-039: real fold/hinge posture for
    // lib/barechat/ui/widgets/adaptive_chat_shell.dart, which otherwise
    // only has a width-breakpoint proxy for "unfolded". Backed by Jetpack
    // WindowManager's documented FoldingFeature API (androidx.window), not
    // a heuristic. An EventChannel, not a MethodChannel like every other
    // channel in this file — a FoldingFeature's state can change live while
    // the app keeps running (unfolding/folding mid-session), unlike any of
    // this file's existing one-shot channels — so the Dart side needs a
    // stream, not a single request/response round trip.
    private val foldStateChannelName = "im.barechat/fold_state"

    // WindowInfoTrackerCallbackAdapter (androidx.window:window-java) wraps
    // WindowInfoTracker's Kotlin-Flow-based API in a plain
    // Consumer<WindowLayoutInfo>/Executor callback shape instead — avoids
    // pulling in a lifecycleScope/coroutines dependency this Activity
    // doesn't otherwise use anywhere else.
    private val windowInfoTrackerAdapter: WindowInfoTrackerCallbackAdapter by lazy {
        WindowInfoTrackerCallbackAdapter(WindowInfoTracker.getOrCreate(this))
    }
    private var foldInfoConsumer: Consumer<WindowLayoutInfo>? = null

    override fun attachBaseContext(base: Context) {
        super.attachBaseContext(base)
    }


    // ONE engine per process, kept alive when this Activity finishes. The host
    // fragment used to destroy the engine with the Activity (FlutterFragment's
    // new-engine arguments set destroy_engine_with_fragment=true, and that is
    // also what an engine returned from provideFlutterEngine gets), so every
    // reopen was a cold Dart start (a second main(), a second native client
    // that the dead isolate never disposed). With a CACHED engine id and
    // shouldDestroyEngineWithHost() == false the fragment only detaches the
    // engine from the Activity (plugins get onDetachedFromActivity, Dart sees
    // AppLifecycleState.detached) and the next Activity reattaches it. The
    // engine is created by provideEngine and put into FlutterEngineCache under
    // ENGINE_ID before super.onCreate, which is before the fragment looks it up.
    override fun getCachedEngineId(): String? = ENGINE_ID

    override fun shouldDestroyEngineWithHost(): Boolean = false

    // True when this Activity instance was created while the engine's isolate
    // was already running (warm reattach): the delegate then runs no
    // entrypoint, and plugins that read the launch intent only when they
    // attach (receive_sharing_intent, app_links) have already been given it.
    private var reattachedToRunningIsolate = false
    private var launchSavedState = false

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        // Before super, so the line sits above Flutter's own setup in logcat.
        Log.i("FlutterJNI-Trace", "t=${android.os.SystemClock.uptimeMillis()}ms MainActivity.onCreate enter")
        val eng = provideEngine(applicationContext)
        reattachedToRunningIsolate = isolateRunning(eng)
        launchSavedState = savedInstanceState != null
        super.onCreate(savedInstanceState)
        // FLAG_SECURE belongs to the window, and Dart applies it only once per
        // process (ScreenSecurity.apply skips a value it already applied), so
        // a reattached engine would leave this new window unprotected. The
        // build alone decides the flag (see the security channel), so apply
        // that decision here, natively, for every new window.
        applyBuildSecureFlag()
        Log.i("FlutterJNI-Trace", "t=${android.os.SystemClock.uptimeMillis()}ms MainActivity.onCreate exit")
    }

    // With a cached engine the delegate's doInitialFlutterViewRun returns
    // before running the entrypoint, so the Dart side is started here, once per
    // engine, at the same point the delegate used to do it: after
    // FragmentActivity.onStart has attached the fragment (plugins attached to
    // this Activity, configureFlutterEngine done) and before any Dart code
    // runs. Same inputs as the delegate: initial route from getInitialRoute(),
    // else the deep-link URI when deep linking is on, else "/"; the app bundle
    // path, entrypoint function/library and entrypoint args from the host.
    override fun onStart() {
        super.onStart()
        val eng = engine ?: return
        if (eng.dartExecutor.isExecutingDart) {
            redeliverNotificationIntentToReattachedEngine(eng)
            return
        }
        var route = getInitialRoute()
        if (route == null) {
            val data = intent?.data
            if (shouldHandleDeeplinking() && data != null) route = data.toString()
        }
        if (route == null) route = "/"
        // Not getAppBundlePath(): FlutterFragmentActivity declares it @NonNull
        // yet returns null unless a debuggable build was started by tooling
        // with ACTION_RUN, and Kotlin's null check on that call killed every
        // normal launch of a release build in onStart. Same rule, read here.
        val toolingBundle = if (
            (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0 &&
            Intent.ACTION_RUN == intent?.action
        ) intent?.dataString else null
        val bundle: String = if (toolingBundle.isNullOrEmpty()) {
            FlutterInjector.instance().flutterLoader().findAppBundlePath()
        } else {
            toolingBundle
        }
        val libraryUri = getDartEntrypointLibraryUri()
        val entrypoint = if (libraryUri == null) {
            DartExecutor.DartEntrypoint(bundle, getDartEntrypointFunctionName())
        } else {
            DartExecutor.DartEntrypoint(bundle, libraryUri, getDartEntrypointFunctionName())
        }
        trace("dartEntrypoint STARTING route=$route", eng, applicationContext)
        eng.navigationChannel.setInitialRoute(route)
        eng.dartExecutor.executeDartEntrypoint(entrypoint, getDartEntrypointArgs())
    }

    // A notification tap that launches a NEW Activity onto a running engine:
    // flutter_local_notifications reads the launching intent only through
    // getNotificationAppLaunchDetails (which Dart calls once, at its start) and
    // its NewIntentListener, so on a reattach the tap would be lost. Deliver it
    // the way FlutterFragment.onNewIntent does, to the plugins' listeners, but
    // only for the plugin's own two notification actions: the share/deep-link
    // plugins already took this intent when they attached, and a second
    // delivery would show a share or link twice. Skipped for a system
    // recreation (saved state) and for a launch from history.
    private fun redeliverNotificationIntentToReattachedEngine(eng: FlutterEngine) {
        if (!reattachedToRunningIsolate || launchSavedState) return
        reattachedToRunningIsolate = false
        val launch = intent ?: return
        if ((launch.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return
        val action = launch.action
        if (action != "SELECT_NOTIFICATION" && action != "SELECT_FOREGROUND_NOTIFICATION") return
        trace("notification intent redelivered to reattached engine action=$action", eng, applicationContext)
        eng.activityControlSurface.onNewIntent(launch)
    }

    // Detached from every Activity (the host fragment called cleanUpFlutterEngine
    // on its way out): the handlers registered in configureFlutterEngine capture
    // this Activity, which would keep a destroyed window tree alive for as long
    // as the engine lives. Replace the Activity-bound ones with handlers that
    // need no Activity; the next Activity's configureFlutterEngine replaces them
    // again. Conversation shortcuts and the long-press timeout never touch the
    // Activity (they run from background sync too) and stay as registered.
    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        if (liveActivity === this) liveActivity = null
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, securityChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // The window flag is applied natively by each new Activity.
                    "setSecureFlag" -> result.success(null)
                    "getBuildFlags" -> result.success(buildFlagsMap())
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, proximityChannelName)
            .setMethodCallHandler { call, result ->
                // No screen to blank without an Activity: both are no-ops.
                if (call.method == "acquireProximityWakeLock" || call.method == "releaseProximityWakeLock") {
                    result.success(null)
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "im.barechat/test_login")
            .setMethodCallHandler { call, result ->
                if (call.method == "getLoginJsonPath") result.success(null) else result.notImplemented()
            }
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun applyBuildSecureFlag() {
        if (!BuildConfig.SCREEN_CAPTURE_ALLOWED) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        // The first drawn frame is the other end of the window the crash
        // happens in: `FlutterView.onSizeChanged` sends viewport metrics to
        // this engine, so "metrics sent" and "first frame drawn" are the two
        // ends we need to see in one logcat to know which side is late.
        // NOTE on the REUSE path: `onFlutterUiDisplayed` will NOT arrive for a
        // listener attached while the UI is already displaying, so on a reused
        // engine the first-frame marker is absent by design — that is why the
        // reuse path logs `isolateRunning` instead, and why the two ends of the
        // window have to be read from the CREATED run, not from a warm start.
        liveActivity = this
        if (uiListenerEngine !== flutterEngine) {
            uiListenerEngine = flutterEngine
            addUiDisplayLogger(flutterEngine)
        }
        // Plugin registration happens in provideEngine (see above), not
        // here. These channels are set up per-Activity instead: the
        // security one needs `window`, which is tied to this Activity
        // instance and changes across activity recreation even though the
        // FlutterEngine itself is cached/shared; the long-press one is just
        // app-specific and unrelated to plugin registration either way.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, securityChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setSecureFlag" -> {
                        // FLAG_SECURE is decided by the BUILD alone. The
                        // argument is deliberately not consulted:
                        // `SCREEN_CAPTURE_ALLOWED` is a compile-time constant
                        // read from `-Pbarechat.screenCapture` and pinned to
                        // false for the release build type in build.gradle.kts,
                        // so an ordinary build -- every release, and a
                        // debug/profile build without the switch -- sets the
                        // flag unconditionally and cannot be talked out of it
                        // by the setting, by a channel message or by anything
                        // else. Before this switch release ignored the argument
                        // as well, so leaving it out of the decision changes no
                        // existing behaviour. A build that asked for capture
                        // clears the flag unconditionally, so the UX audit can
                        // screenshot even a fresh install, where "hide app
                        // content in recents" defaults to on and used to put
                        // the flag straight back.
                        //
                        // Letting that setting decide the flag again, in
                        // release or anywhere else, is a separate decision and
                        // not part of this fix. The invariants are asserted by
                        // test/barechat/flag_secure_release_guard_test.dart.
                        applyBuildSecureFlag()
                        result.success(null)
                    }
                    // The build-time switch for the accessibility overlay. Read
                    // from the same place the capture switch lives: a
                    // compile-time constant, false in release by a literal in
                    // build.gradle.kts, so Dart cannot turn it on and there is
                    // no runtime surface to flip it.
                    "getBuildFlags" -> result.success(buildFlagsMap())
                    else -> result.notImplemented()
                }
            }

        // REQ-PLAT-028: see field doc comments above for why a wake lock,
        // not raw sensor reads, and why isWakeLockLevelSupported is checked
        // before ever calling newWakeLock (not every device/API level
        // supports PROXIMITY_SCREEN_OFF_WAKE_LOCK).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, proximityChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "acquireProximityWakeLock" -> {
                        acquireProximityWakeLock()
                        result.success(null)
                    }
                    "releaseProximityWakeLock" -> {
                        releaseProximityWakeLock()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        // REQ-PLAT-031: see shortcutsChannelName's doc comment above. Two
        // methods: publish (called right before/alongside every room
        // notification — see sync_usecase.dart's `_showRoomNotification`)
        // and remove (called when a room is left — see
        // BareChatBackend.leaveRoom). Both are best-effort on the Dart
        // side (ConversationShortcuts catches every exception), so
        // failures here are surfaced via `result.success(false)`/swallowed
        // rather than `result.error(...)` — a shortcut that fails to
        // publish should degrade to the pre-existing "no bubble offered"
        // behavior, not crash the app or the notification path that
        // depends on this completing.
        // The handler captures only the application context, never this Activity:
        // it must keep working while no Activity exists (background sync posts
        // notifications and publishes shortcuts) and must not pin a destroyed
        // Activity in the surviving engine.
        val appContext = applicationContext
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, shortcutsChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "publishConversationShortcut" -> {
                        result.success(publishConversationShortcut(appContext, call.arguments as? Map<*, *>))
                    }
                    "removeConversationShortcut" -> {
                        val roomId = call.arguments as? String
                        if (roomId != null) {
                            try {
                                ShortcutManagerCompat.removeLongLivedShortcuts(appContext, listOf(roomId))
                            } catch (e: Exception) {
                                // Best-effort — see doc comment above.
                            }
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        // REQ-PLAT-020: ViewConfiguration.getLongPressTimeout() already
        // resolves Android's accessibility "Touch and hold delay" setting
        // (Settings.Secure.LONG_PRESS_TIMEOUT) when the user has configured
        // one, falling back to the platform default (500ms) otherwise —
        // this exposes that same value to Dart so BareChat's own
        // long-press gestures (message/room context menus) honor it
        // instead of Flutter's hardcoded 500ms (see
        // lib/barechat/features/long_press_timeout.dart).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "im.barechat/long_press_timeout")
            .setMethodCallHandler { call, result ->
                if (call.method == "getLongPressTimeout") {
                    result.success(ViewConfiguration.getLongPressTimeout())
                } else {
                    result.notImplemented()
                }
            }

        // "Save file": copy a local file into the PUBLIC Downloads
        // collection, Download/BareChat/<name> (see saveLocalFileToDisk in
        // lib/barechat/features/image_download.dart). Answers the real path.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "im.barechat/public_downloads")
            .setMethodCallHandler { call, result ->
                if (call.method == "saveFile") {
                    val src = call.argument<String>("path")
                    val name = call.argument<String>("name")
                    val mime = call.argument<String>("mime") ?: "application/octet-stream"
                    if (src == null || name == null) {
                        result.error("bad_args", "path and name are required", null)
                    } else {
                        Thread {
                            try {
                                val shown = savePublicDownload(src, name, mime)
                                runOnUiThread { result.success(shown) }
                            } catch (e: Exception) {
                                Log.w("BareChat", "public download save failed", e)
                                runOnUiThread { result.error("save_failed", e.toString(), null) }
                            }
                        }.start()
                    }
                } else {
                    result.notImplemented()
                }
            }

        // Automated-login hook, Android half (see the Dart side in
        // lib/barechat/features/dev_test_login.dart): Android gives a
        // launched app no environment to inherit, so the JSON file the
        // desktop hook names through BARECHAT_TEST_LOGIN is named here
        // as a launch intent extra instead. An ordinary launch carries
        // no such extra, and this answers null for it, which leaves
        // the hook inert exactly like an unset variable on desktop.
        // Read at call time, never cached: the launching intent is the
        // only place the path exists, and a warm start is a new intent.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "im.barechat/test_login")
            .setMethodCallHandler { call, result ->
                if (call.method == "getLoginJsonPath") {
                    result.success(intent.getStringExtra("im.barechat.TEST_LOGIN"))
                } else {
                    result.notImplemented()
                }
            }

        // REQ-PLAT-039: see foldStateChannelName's field doc comment above.
        // Registered/unregistered per Dart-side listener (onListen/onCancel)
        // rather than tied to this Activity's own lifecycle methods — the
        // standard EventChannel pattern, and it means a listener is only
        // ever live while lib/barechat/features/fold_state.dart actually has
        // one, rather than for this Activity's entire lifetime regardless.
        //
        // Registered ONCE per engine, with a process-level sink: a Dart
        // subscription outlives the Activity now (the engine does), so a new
        // StreamHandler per Activity would orphan it. The Activity that is
        // currently attached feeds the sink; a new Activity re-registers its own
        // WindowInfoTracker listener on the still-open sink below.
        if (foldChannelEngine !== flutterEngine) {
            foldChannelEngine = flutterEngine
            installFoldChannel(flutterEngine)
        }
        foldEvents?.let { startFoldListening(it) }
    }

    private fun startFoldListening(events: EventChannel.EventSink) {
        stopFoldListening()
        val consumer = Consumer<WindowLayoutInfo> { info ->
            events.success(foldStateMap(info))
        }
        foldInfoConsumer = consumer
        windowInfoTrackerAdapter.addWindowLayoutInfoListener(
            this,
            Executor { command -> command.run() },
            consumer,
        )
    }

    private fun stopFoldListening() {
        foldInfoConsumer?.let { windowInfoTrackerAdapter.removeWindowLayoutInfoListener(it) }
        foldInfoConsumer = null
    }

    // REQ-PLAT-039: the one FoldingFeature (if any) among this
    // WindowLayoutInfo's displayFeatures, serialized to the plain
    // string-keyed map lib/barechat/features/fold_state.dart's
    // `FoldState._parse` expects. "state"/"orientation" are "none" (rather
    // than omitted) when no FoldingFeature is present at all — e.g. a
    // non-foldable device, or a foldable this OS/library combination can't
    // report on — since Dart's FoldPosture/FoldOrientation enums both model
    // that absence as their own explicit case, not an error.
    private fun foldStateMap(info: WindowLayoutInfo): Map<String, Any?> {
        val folding = info.displayFeatures.filterIsInstance<FoldingFeature>().firstOrNull()
            ?: return mapOf("state" to "none", "orientation" to "none")
        val state = when (folding.state) {
            FoldingFeature.State.HALF_OPENED -> "half_opened"
            FoldingFeature.State.FLAT -> "flat"
            else -> "none"
        }
        val orientation = when (folding.orientation) {
            FoldingFeature.Orientation.HORIZONTAL -> "horizontal"
            FoldingFeature.Orientation.VERTICAL -> "vertical"
            else -> "none"
        }
        return mapOf("state" to state, "orientation" to orientation, "isSeparating" to folding.isSeparating)
    }

    // REQ-PLAT-028: acquire the proximity wake lock, guarding both against
    // devices/API levels that don't support this wake-lock level at all
    // (isWakeLockLevelSupported — not every OEM/AOSP build does) and
    // against calling PowerManager.newWakeLock more than once while a lock
    // is already held (idempotent no-op instead of leaking a second lock).
    @Suppress("DEPRECATION")
    private fun acquireProximityWakeLock() {
        if (proximityWakeLock?.isHeld == true) return
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            if (!pm.isWakeLockLevelSupported(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK)) return
            val wakeLock = pm.newWakeLock(
                PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK,
                "im.barechat:ProximityWakeLock",
            )
            wakeLock.setReferenceCounted(false)
            wakeLock.acquire()
            proximityWakeLock = wakeLock
        } catch (e: Exception) {
            // Never let an unsupported/unexpected wake-lock failure crash
            // an in-progress call — the call itself works fine either way,
            // this is purely a screen-blanking nicety.
            proximityWakeLock = null
        }
    }

    private fun releaseProximityWakeLock() {
        try {
            proximityWakeLock?.let { if (it.isHeld) it.release() }
        } catch (e: Exception) {
            // Already released/not held — nothing to do.
        } finally {
            proximityWakeLock = null
        }
    }

    override fun onDestroy() {
        // Defensive: an Activity recreation/teardown mid-call shouldn't be
        // able to leak a held wake lock past this Activity's lifetime.
        releaseProximityWakeLock()
        // Same reasoning for the fold-state listener (REQ-PLAT-039): normally
        // torn down via EventChannel's own onCancel, but this Activity could
        // be destroyed without Dart ever cancelling (e.g. the process is
        // killed outright) — defensively unregister rather than leak a
        // listener tied to a WindowInfoTracker query for a now-destroyed
        // Activity.
        stopFoldListening()
        if (liveActivity === this) liveActivity = null
        super.onDestroy()
    }

    // ── keyboard probe ──────────────────────────────────────────────────────
    //
    // A focused field on screen with no keyboard, on any focus path, warm or
    // cold, and no exception anywhere: the app-side chain between the field
    // being focused and the IME being asked for is invisible from Dart, because
    // the request is made by the engine's TextInputPlugin calling
    // InputMethodManager directly. These lines are the only place inside the
    // app where the state that decides that call can be read.
    //
    // What each field discriminates:
    //
    //   isActive   — InputMethodManager's own answer to "is this view a valid
    //                input-method target". False while a field is focused means
    //                the window cannot show an IME no matter what the
    //                framework asked for.
    //   editor     — View.onCheckIsTextEditor: what the focused view tells the
    //                window manager about itself. False means the editing
    //                client is not attached to that view.
    //   flags      — window attributes, so FLAG_ALT_FOCUSABLE_IM (0x2000) can
    //                be read off a running build instead of inferred.
    //   accepting  — whether any input method is currently accepting text.
    //
    // Read them together with `dumpsys input_method`: mShowRequested=false with
    // a focused field means the framework never asked, while
    // mShowRequested=true with isActive=false means the ask arrived at a
    // window that cannot show one.
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus) return
        // Three samples: the first lands before the engine has settled, the
        // last is past the point where a raised keyboard would be visible, so
        // a run that shows three identical lines and no keyboard is itself the
        // measurement — one line could be a race with the first frame.
        listOf(500L, 1500L, 4000L).forEach { delayMs ->
            imeProbeHandler.postDelayed({ logImeProbe("focus+$delayMs") }, delayMs)
        }
    }

    private fun logImeProbe(reason: String) {
        // Debug-only, by the same rule the accessibility overlay follows: a
        // diagnostic that ships enabled in a release build is a release build
        // that has to keep the diagnostic forever. The probe is a debugging
        // aid, so it is pinned off outside debug rather than left at the
        // caller's discretion.
        if (!BuildConfig.DEBUG) return
        val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager ?: return
        val focus = window.currentFocus
        val attrs = window.attributes
        Log.i(
            IME_PROBE_TAG,
            "imeProbe reason=$reason focus=${focus?.javaClass?.name} " +
                "isEditor=${focus?.onCheckIsTextEditor()} " +
                "isActive=${focus?.let { imm.isActive(it) }} " +
                "acceptingText=${imm.isAcceptingText} " +
                "flags=0x${Integer.toHexString(attrs.flags)} " +
                "softInputMode=0x${Integer.toHexString(attrs.softInputMode)}",
        )
    }

    companion object {
        // Id under which the process's one engine sits in FlutterEngineCache.
        private const val ENGINE_ID = "im.barechat.main_engine"

        // The Activity currently attached to the engine (null while none is),
        // and the fold-state plumbing that must outlive any one Activity.
        private var liveActivity: MainActivity? = null
        private var uiListenerEngine: FlutterEngine? = null
        private var foldChannelEngine: FlutterEngine? = null
        private var foldEvents: EventChannel.EventSink? = null

        private fun buildFlagsMap(): Map<String, Any?> =
            mapOf("devOverlayAllowed" to BuildConfig.DEV_OVERLAY_ALLOWED)

        // The two helpers below live here, not in the Activity, so the objects
        // they register in the surviving engine cannot hold the Activity that
        // happened to be the first one attached.
        private fun addUiDisplayLogger(flutterEngine: FlutterEngine) {
            // The first drawn frame is the other end of the window the crash
            // happens in: `FlutterView.onSizeChanged` sends viewport metrics to
            // this engine, so "metrics sent" and "first frame drawn" are the two
            // ends we need to see in one logcat to know which side is late.
            // NOTE on the REUSE path: `onFlutterUiDisplayed` will NOT arrive for
            // a listener attached while the UI is already displaying, so on a
            // reused engine the first-frame marker is absent by design. One
            // listener per engine, not per Activity.
            flutterEngine.renderer.addIsDisplayingFlutterUiListener(
                object : FlutterUiDisplayListener {
                    override fun onFlutterUiDisplayed() {
                        Log.i(TRACE_TAG, "t=${android.os.SystemClock.uptimeMillis()}ms flutterUiDisplayed")
                    }

                    override fun onFlutterUiNoLongerDisplayed() {
                        // No-op: only the first frame needs a marker.
                    }
                },
            )
        }

        private fun installFoldChannel(flutterEngine: FlutterEngine) {
            EventChannel(flutterEngine.dartExecutor.binaryMessenger, "im.barechat/fold_state")
                .setStreamHandler(object : EventChannel.StreamHandler {
                    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                        foldEvents = events
                        liveActivity?.startFoldListening(events)
                    }

                    override fun onCancel(arguments: Any?) {
                        foldEvents = null
                        liveActivity?.stopFoldListening()
                    }
                })
        }

        // REQ-PLAT-031: builds and publishes the dynamic shortcut a room's
        // notification `shortcutId` needs to exist in order for Android to
        // offer bubbling/Priority Conversation treatment. [args] is the raw
        // Dart-side argument map (see ConversationShortcuts.publish): "roomId"/
        // "shortLabel" are required, "longLabel"/"personName"/"personIcon" are
        // optional (personIcon is the room-avatar bytes already resolved on
        // the Dart side — reused as-is rather than re-fetched here). Returns
        // whether the shortcut was actually published, so the Dart side can
        // (in principle) tell the two apart even though it currently treats
        // both as best-effort.
        fun publishConversationShortcut(ctx: Context, args: Map<*, *>?): Boolean {
            if (args == null) return false
            // `?: return false` (rather than `isNullOrEmpty()`, which wouldn't
            // let Kotlin smart-cast these to non-null String afterward) so
            // roomId/shortLabel are usable below without further null checks.
            val roomId = (args["roomId"] as? String)?.takeIf { it.isNotEmpty() } ?: return false
            val shortLabel = (args["shortLabel"] as? String)?.takeIf { it.isNotEmpty() } ?: return false
            return try {
                val longLabel = args["longLabel"] as? String ?: shortLabel
                val personName = args["personName"] as? String ?: shortLabel
                val iconBytes = args["personIcon"] as? ByteArray

                val personBuilder = Person.Builder().setName(personName)
                if (iconBytes != null) {
                    val bitmap = BitmapFactory.decodeByteArray(iconBytes, 0, iconBytes.size)
                    if (bitmap != null) {
                        personBuilder.setIcon(IconCompat.createWithBitmap(bitmap))
                    }
                }

                // Targets the same im.barechat://chat/<roomId> deep link
                // already registered as an intent-filter on this Activity (see
                // AndroidManifest.xml, and lib/barechat/features/deep_links.dart's
                // `targetFromUri` for the matching Dart-side parser) so tapping
                // this shortcut/bubble opens directly to this room.
                val intent = Intent(Intent.ACTION_VIEW, Uri.parse("im.barechat://chat/" + Uri.encode(roomId)))
                    .setClass(ctx, MainActivity::class.java)

                val shortcut = ShortcutInfoCompat.Builder(ctx, roomId)
                    .setShortLabel(shortLabel)
                    .setLongLabel(longLabel)
                    .setPerson(personBuilder.build())
                    .setLocusId(LocusIdCompat(roomId))
                    .setCategories(setOf(SHORTCUT_CATEGORY_CONVERSATION))
                    .setLongLived(true)
                    .setIntent(intent)
                    .build()
                ShortcutManagerCompat.pushDynamicShortcut(ctx, shortcut)
                true
            } catch (e: Exception) {
                // Best-effort — see shortcutsChannelName's doc comment: a
                // failed publish degrades to "no bubble offered", not a crash.
                false
            }
        }

        // Tag for the keyboard probe (see onWindowFocusChanged). Read it with
        // `adb logcat -s BareChatImeProbe`.
        private const val IME_PROBE_TAG = "BareChatImeProbe"

        // Samples the IME state after the window takes focus, so a run that
        // raises no keyboard still leaves three comparable lines behind.
        private val imeProbeHandler = android.os.Handler(android.os.Looper.getMainLooper())

        // Tag for the start-window trace. Read it with
        // `adb logcat -s FlutterJNI-Trace` — the lines are what tells us
        // whether the crash's "viewport metrics arrive before the engine is
        // attached to native" happens before, during or after engine setup.
        private const val TRACE_TAG = "FlutterJNI-Trace"

        // A stable per-process identity for the engine, so the trace shows the
        // SAME engine being reused across Activity instances rather than two
        // look-alike engines. `hashCode()` is not it: it is overridable.
        private fun engineTag(engine: FlutterEngine?): String =
            engine?.let { "engine-${System.identityHashCode(it)}" } ?: "engine-none"

        // Records, with a wall-clock stamp relative to process start, where
        // this app is when the engine is handed over. The startup sequence in
        // lib/main.dart is NOT changed by this — the trace only says when.
        private fun trace(message: String, engine: FlutterEngine?, context: Context?) {
            Log.i(
                TRACE_TAG,
                "t=${android.os.SystemClock.uptimeMillis()}ms $message " +
                    "engine=${engineTag(engine)} " +
                    "context=${context?.javaClass?.simpleName}/${context?.let { System.identityHashCode(it) }}",
            )
        }

        // Is this engine's Dart isolate executing? That is the closest thing
        // the public API exposes to "the native side is attached" — the crash
        // says FlutterJNI.ensureAttachedToNative() threw, and that call only
        // has a working native to talk to while the isolate runs. It is a
        // proxy, not the flag itself: the log line names it `isolateRunning`,
        // so a reader does not mistake it for a guarantee about JNI state.
        private fun isolateRunning(engine: FlutterEngine?): Boolean =
            engine?.dartExecutor?.isExecutingDart() ?: false

        var engine: FlutterEngine? = null
        fun provideEngine(context: Context): FlutterEngine {
            val existing = engine
            if (existing != null) {
                // Reuse is the path the crash hunt is now aimed at: a warm
                // start (no pm clear) is where the crash was seen and where a
                // cold start is clean. Log the isolate state here so one
                // logcat says whether a reused engine was still attached to
                // its native side when the new Activity's FlutterView reported
                // its size.
                trace(
                    "provideEngine REUSED isolateRunning=${isolateRunning(existing)}",
                    existing,
                    context,
                )
                return existing
            }
            // (context, dartVmArgs = none, automaticallyRegisterPlugins = true,
            // waitForRestorationData = false). The application context, so the
            // engine never pins an Activity. The Dart entrypoint is NOT run
            // here: MainActivity.onStart runs it once the engine is attached.
            val eng = FlutterEngine(context.applicationContext, emptyArray(), true, false)
            engine = eng
            FlutterEngineCache.getInstance().put(ENGINE_ID, eng)
            // The engine now outlives Activities (see getCachedEngineId), so
            // nothing in this app destroys it. Should something still do so
            // (the embedding on a fatal error, a plugin), a destroyed engine
            // has its FlutterJNI detached from native and handing it to the
            // next Activity throws "FlutterJNI is not attached to native": so
            // forget it, in both places, the moment it is about to be
            // destroyed, and the next launch builds a fresh one.
            eng.addEngineLifecycleListener(
                object : FlutterEngine.EngineLifecycleListener {
                    override fun onPreEngineRestart() {
                        // Hot restart of the engine keeps it usable.
                    }

                    override fun onEngineWillDestroy() {
                        if (FlutterEngineCache.getInstance().get(ENGINE_ID) === eng) {
                            FlutterEngineCache.getInstance().remove(ENGINE_ID)
                        }
                        if (engine === eng) {
                            engine = null
                            trace("provideEngine DISCARDED destroyed engine", eng, null)
                        }
                    }
                },
            )
            trace(
                "provideEngine CREATED isolateRunning=${isolateRunning(eng)}",
                eng,
                context,
            )
            return eng
        }
    }

    // Copies [srcPath] to Download/BareChat/ of the shared storage. API 29+: MediaStore.Downloads
    // (pending flag while the bytes are written; MediaStore picks a unique name on collision).
    // API < 29: Environment public Downloads dir (needs WRITE_EXTERNAL_STORAGE, declared in the
    // manifest); a unique name is chosen by hand. Returns the real display path.
    private fun savePublicDownload(srcPath: String, name: String, mime: String): String {
        if (android.os.Build.VERSION.SDK_INT >= 29) {
            val values = android.content.ContentValues().apply {
                put(android.provider.MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(android.provider.MediaStore.MediaColumns.MIME_TYPE, mime)
                put(android.provider.MediaStore.MediaColumns.RELATIVE_PATH, "Download/BareChat")
                put(android.provider.MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val resolver = contentResolver
            val uri = resolver.insert(
                android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI, values
            ) ?: throw java.io.IOException("MediaStore insert returned null")
            try {
                resolver.openOutputStream(uri)!!.use { out ->
                    java.io.File(srcPath).inputStream().use { it.copyTo(out) }
                }
                val done = android.content.ContentValues()
                done.put(android.provider.MediaStore.MediaColumns.IS_PENDING, 0)
                resolver.update(uri, done, null, null)
            } catch (e: Exception) {
                resolver.delete(uri, null, null)
                throw e
            }
            var shown = name
            resolver.query(
                uri, arrayOf(android.provider.MediaStore.MediaColumns.DISPLAY_NAME), null, null, null
            )?.use { if (it.moveToFirst()) shown = it.getString(0) }
            return "/storage/emulated/0/Download/BareChat/" + shown
        }
        val dir = java.io.File(
            android.os.Environment.getExternalStoragePublicDirectory(
                android.os.Environment.DIRECTORY_DOWNLOADS
            ), "BareChat"
        )
        if (!dir.isDirectory && !dir.mkdirs()) throw java.io.IOException("cannot create " + dir)
        val dot = name.lastIndexOf('.')
        val stem = if (dot > 0) name.substring(0, dot) else name
        val ext = if (dot > 0) name.substring(dot) else ""
        var dest = java.io.File(dir, name)
        var i = 1
        while (dest.exists()) dest = java.io.File(dir, stem + " (" + (i++) + ")" + ext)
        java.io.File(srcPath).copyTo(dest)
        android.media.MediaScannerConnection.scanFile(this, arrayOf(dest.path), null, null)
        return dest.path
    }
}
