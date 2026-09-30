// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
package im.barechat

import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.PowerManager
import android.view.WindowManager
import android.view.ViewConfiguration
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


    override fun provideFlutterEngine(context: Context): FlutterEngine? {
        return provideEngine(this)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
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
                        if (!BuildConfig.SCREEN_CAPTURE_ALLOWED) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        }
                        result.success(null)
                    }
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
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, shortcutsChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "publishConversationShortcut" -> {
                        result.success(publishConversationShortcut(call.arguments as? Map<*, *>))
                    }
                    "removeConversationShortcut" -> {
                        val roomId = call.arguments as? String
                        if (roomId != null) {
                            try {
                                ShortcutManagerCompat.removeLongLivedShortcuts(this, listOf(roomId))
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

        // REQ-PLAT-039: see foldStateChannelName's field doc comment above.
        // Registered/unregistered per Dart-side listener (onListen/onCancel)
        // rather than tied to this Activity's own lifecycle methods — the
        // standard EventChannel pattern, and it means a listener is only
        // ever live while lib/barechat/features/fold_state.dart actually has
        // one, rather than for this Activity's entire lifetime regardless.
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, foldStateChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    val consumer = Consumer<WindowLayoutInfo> { info ->
                        events.success(foldStateMap(info))
                    }
                    foldInfoConsumer = consumer
                    windowInfoTrackerAdapter.addWindowLayoutInfoListener(
                        this@MainActivity,
                        Executor { command -> command.run() },
                        consumer,
                    )
                }

                override fun onCancel(arguments: Any?) {
                    foldInfoConsumer?.let { windowInfoTrackerAdapter.removeWindowLayoutInfoListener(it) }
                    foldInfoConsumer = null
                }
            })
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
        foldInfoConsumer?.let { windowInfoTrackerAdapter.removeWindowLayoutInfoListener(it) }
        foldInfoConsumer = null
        super.onDestroy()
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
    private fun publishConversationShortcut(args: Map<*, *>?): Boolean {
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
                .setClass(this, MainActivity::class.java)

            val shortcut = ShortcutInfoCompat.Builder(this, roomId)
                .setShortLabel(shortLabel)
                .setLongLabel(longLabel)
                .setPerson(personBuilder.build())
                .setLocusId(LocusIdCompat(roomId))
                .setCategories(setOf(SHORTCUT_CATEGORY_CONVERSATION))
                .setLongLived(true)
                .setIntent(intent)
                .build()
            ShortcutManagerCompat.pushDynamicShortcut(this, shortcut)
            true
        } catch (e: Exception) {
            // Best-effort — see shortcutsChannelName's doc comment: a
            // failed publish degrades to "no bubble offered", not a crash.
            false
        }
    }

    companion object {
        var engine: FlutterEngine? = null
        fun provideEngine(context: Context): FlutterEngine {
            val eng = engine ?: FlutterEngine(context, emptyArray(), true, false)
            engine = eng
            return eng
        }
    }
}
