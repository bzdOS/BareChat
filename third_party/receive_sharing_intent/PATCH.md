# Local fork: receive_sharing_intent 1.9.0 + SecurityException fix

## Why this fork exists (REQ-MEDIA-041)

Selecting BareChat from the real Android share sheet (e.g. sharing a
screenshot) crashed the app outright. `adb logcat`:

```
java.lang.SecurityException: im.barechat has no access to content://media/external/images/media/32
...
FATAL EXCEPTION: main
```

The exception is thrown very early — during the `LaunchActivityItem`
transaction that delivers the `ACTION_SEND` intent to `MainActivity`,
before any of BareChat's own Dart code runs. Root-caused to
`FileDirectory.getDataColumn()` in this plugin's Kotlin implementation:
it calls `context.contentResolver.query(uri, ...)` on the shared
`content://` Uri (and, further down, `getType()`/`openInputStream()`) with
no `try`/`catch` around any of them. A `SecurityException` from a
`ContentResolver` call on a Uri whose share-sheet-granted read permission
isn't in effect yet at that exact point in the Activity's cold-launch
sequence propagates uncaught, straight through
`ReceiveSharingIntentPlugin.onAttachedToActivity()` (called from Flutter's
own engine-attach code, itself called from `Activity.onCreate()` before
`MainActivity` gets to run any of its own code), and crashes the whole
process.

This is not a one-off: it's a long-standing, still-open upstream bug —
[KasemJaffer/receive_sharing_intent#173](https://github.com/KasemJaffer/receive_sharing_intent/issues/173),
"Crash when share image to my app closed", filed 2021, reporting the
identical `has no access to content://media/external/images/media/<id>`
message, still unfixed as of this writing (repo last pushed 2026-06-25,
261 open issues, no PR against this method). Not something BareChat can
fix upstream in a reasonable time, and not something BareChat's own
Dart/Kotlin code can intercept: MainActivity has no lifecycle hook that
runs before the plugin's `onAttachedToActivity`, since the plugin's own
early-attach crash happens inside the same `super.onCreate()` call that
MainActivity never gets to run code ahead of (MainActivity doesn't
override `onCreate()`, and even `attachBaseContext()` runs no earlier
than plugin attach relative to this specific callback chain). Patching
this plugin's own resolution code is the only fix that runs at the right
point.

## The patch

`android/src/main/kotlin/com/kasem/receive_sharing_intent/FileDirectory.kt`,
`getDataColumn()`: every `ContentResolver` call in this method
(`query()` for `_display_name`, `getType()`, `openInputStream()`, and the
non-authority-Uri `query()` for `_data`) is now wrapped in a
`catch (exception: SecurityException)` that logs a warning and degrades
to "this file's metadata/content could not be resolved" (a `null` return,
or a generated placeholder filename) instead of letting the exception
propagate.

`ReceiveSharingIntentPlugin.kt`, `getThumbnailAndDuration()`: for a shared
video the plugin reads a thumbnail and the duration with
`MediaMetadataRetriever.setDataSource(path)`. A video the app cannot read
(a `file://` path outside its storage access, a broken file) threw
`IllegalArgumentException` uncaught from `onNewIntent` and killed the app
(stand run 05.12: `FATAL EXCEPTION: main ... MediaMetadataRetriever.setDataSource
... onNewIntent`). The retriever calls are now in a `try`, a
`RuntimeException` degrades to no thumbnail and no duration, and `release()`
runs in `finally`. Nothing else in the plugin changed.

This does not silently hide a real problem: if the permission genuinely
never becomes available, the specific shared file just doesn't come
through (same as any other resolver failure this method already handled
via `cursor == null`) — instead of the entire app being killed over one
unreadable attachment.

## Shared files and names

`SharePaths.kt`, `FileDirectory.getAbsolutePath()`, `toJsonObject()`: only
`content://` Uris of other apps' providers are taken, and each is copied through
`openInputStream` into a new directory of the transfer under
`cacheDir/shared_in`; no Uri is turned into a path of the file behind it (the
app may not read shared storage, and the grant opens the Uri only). The copy is
named by `DISPLAY_NAME` reduced to its last component. A file that cannot be
copied leaves nothing behind and is handed on as its bare name, which the Dart
side reports as unreadable. The thumbnail goes under `shared_in` too, and the
Dart side removes the copies when the transfer is over. `EXTRA_TEXT` without a
file is always of type text, and a file is never of type text whatever its MIME
type. Guarded by `scripts/test_share_intake_kotlin.py`.

## Only shares are taken

`ReceiveSharingIntentPlugin.handleIntent()`: `ACTION_SEND` and
`ACTION_SEND_MULTIPLE` only, at the first launch and in `onNewIntent`. Upstream
also takes every `ACTION_VIEW` as shared content; here a link into the app is
read by `app_links` alone, and the manifest offers the app for no file to view.
`ShareIntentHandler` drops a value that is such a link as well. Guarded by
`scripts/test_share_intake_kotlin.py`.

## How to remove this fork

Once either of these happens, drop `third_party/receive_sharing_intent/`
and the `dependency_overrides` entry in the root `pubspec.yaml`, and go
back to the plain hosted `receive_sharing_intent: ^1.9.0` (or whatever
newer version fixes it):

- Upstream merges a fix for
  [#173](https://github.com/KasemJaffer/receive_sharing_intent/issues/173)
  (or any fix that wraps `FileDirectory`'s
  `ContentResolver` calls in exception handling) and BareChat upgrades
  past that release, or
- BareChat migrates off this plugin entirely for a share-intent handling
  approach that doesn't eagerly resolve Uri metadata during activity
  attach.
