// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-MEDIA-039: on-device root-cause for the composer's "Attach a file" ->
/// "Photos & Videos" flow resolving to the plain Android DocumentsUI "Files"
/// browser instead of a photo grid on a device with no dedicated Android
/// Photo Picker registered under a narrow mime type (a minimal LineageOS
/// build was the on-device repro, but this applies to any such device).
///
/// image_picker_android's own Android platform implementation
/// (`ImagePickerAndroid.useAndroidPhotoPicker`, see its own doc comment:
/// "Currently defaults to false, but the default is subject to change")
/// defaults to *not* using AndroidX's `PickVisualMedia`/
/// `PickMultipleVisualMedia` activity-result contracts at all. Left at that
/// default, every "Photos & Videos" pick instead falls back to a raw
/// `Intent(ACTION_GET_CONTENT)` with `type("*/*")` — confirmed on-device via
/// `adb logcat`'s `ActivityTaskManager: START ... typ=*/* ...
/// cmp=com.android.documentsui/.picker.TrampolineActivity`. That `"*/*"`
/// wildcard type does not match the narrower `image/*`/`video/*`
/// intent-filter the system's own dedicated Photo Picker
/// (`com.android.providers.media.module`'s `PhotoPickerGetContentActivity`)
/// registers under for `ACTION_GET_CONTENT` — confirmed present on the very
/// same device via `dumpsys package resolver-table`, so it isn't that the
/// picker doesn't exist there at all — so Android resolution skips straight
/// past it to the one thing that *does* declare a literal `"*/*"` filter:
/// DocumentsUI's generic "Files" browser.
///
/// That alone is a UX regression (a slower, heavier file browser instead of
/// a lightweight photo grid), but it also matters causally for
/// REQ-MEDIA-039's actual staging failure: DocumentsUI takes longer to
/// browse than a purpose-built photo grid, and that extra time (plus
/// DocumentsUI's own thumbnail/provider work) gives Android's low-memory
/// killer more opportunity to reclaim BareChat's own process while the user
/// is still in the native picker — which is exactly the process-death race
/// `lib/barechat/ui/chat_view.dart`'s `_recoverLostMediaPick` (this same
/// req ID) now recovers from. Opting into the real contract here doesn't
/// replace that recovery (a device with no Photo Picker at all still falls
/// back to a picker of some kind, per `PickVisualMedia`'s own fallback, and
/// that fallback can still be slow), but it does mean any device that *does*
/// have a dedicated Photo Picker registered actually gets it, closing the
/// gap between what this app offers and what's already on the device.
library;

import 'dart:io';

import 'package:image_picker_android/image_picker_android.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

/// Opts into AndroidX's `PickVisualMedia` activity-result contract for every
/// "Photos & Videos" pick, on Android only. Call once, at startup, before
/// any picker use — see `main.dart`. A no-op on every other platform (the
/// registered [ImagePickerPlatform.instance] there is never
/// [ImagePickerAndroid], so the type check below simply fails and nothing
/// happens), and a no-op if some future plugin version changes how its
/// Android implementation is registered (same defensive `is` check).
void enableAndroidPhotoPicker() {
  if (!Platform.isAndroid) return;
  final platform = ImagePickerPlatform.instance;
  if (platform is ImagePickerAndroid) {
    platform.useAndroidPhotoPicker = true;
  }
}
