// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
package im.barechat.shell

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// START_SHELL_ACTIVITY
/// purpose: Android runner of the thin shell: a window for the shared client.
/// intent: The one thing the client cannot do for itself on Android is read
///   the launch intent, so this activity answers the same
///   `im.barechat/test_login` channel the root runner does (see
///   lib/barechat/features/dev_test_login.dart): a debug launch that carries
///   the `im.barechat.TEST_LOGIN` extra signs in without typing, which is what
///   lets an automated run photograph the chat list. Everything else is the
///   client's.
// END_SHELL_ACTIVITY
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "im.barechat/test_login")
            .setMethodCallHandler { call, result ->
                if (call.method == "getLoginJsonPath") {
                    result.success(intent.getStringExtra("im.barechat.TEST_LOGIN"))
                } else {
                    result.notImplemented()
                }
            }
    }
}
