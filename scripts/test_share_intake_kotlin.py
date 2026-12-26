#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Compiles the share plugin's Kotlin against stand-ins for Android and Flutter, with the Kotlin compiler the Android build has
downloaded, and runs them. Skipped where that compiler is not there."""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PLUGIN = ROOT / ('third_party/receive_sharing_intent/android/src/main/kotlin/'
                 'com/kasem/receive_sharing_intent')
SOURCES = [PLUGIN / name for name in
           ('SharePaths.kt', 'FileDirectory.kt', 'ReceiveSharingIntentPlugin.kt')]
CASES = r'''
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import com.kasem.receive_sharing_intent.FileDirectory
import com.kasem.receive_sharing_intent.ReceiveSharingIntentPlugin
import com.kasem.receive_sharing_intent.SharePaths
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.file.Files

fun must(ok: Boolean, what: String) { if (!ok) throw AssertionError(what) }

fun main(args: Array<String>) {
    val root = File(args[0]).canonicalFile
    for ((given, kept) in listOf("a.jpg" to "a.jpg", "../shared_prefs/p.xml" to "p.xml",
            "/data/data/x/files/s" to "s", "..\\\\b" to "b", "a\u0000b" to "ab",
            ".." to null, "." to null, "x/" to null, "" to null, null to null)) {
        must(SharePaths.baseName(given) == kept, "name $given -> ${SharePaths.baseName(given)}")
    }
    for (mime in listOf("text/plain", "text/csv", "text/html", "text/x-vcard", null)) {
        must(SharePaths.sharedType(true, mime) == "file", "a file of $mime")
        must(SharePaths.sharedType(false, mime) == "text", "text of $mime")
    }
    must(SharePaths.sharedType(true, "image/png") == "image", "image")
    must(SharePaths.sharedType(true, "video/mp4") == "video", "video")
    must(SharePaths.baseName("ж".repeat(400))!!.toByteArray().size <= 200, "long name")

    val cache = File(root, "app/cache")
    val one = SharePaths.freshDir(cache)
    val two = SharePaths.freshDir(cache)
    must(one != two && one.isDirectory && two.isDirectory, "a directory per transfer")
    must(SharePaths.inside(one, "a") == File(one, "a"), "inside")
    must(SharePaths.inside(one, "..") == null, "parent")
    File(root, "s").writeText("s")
    Files.createSymbolicLink(File(one, "l").toPath(), File(root, "s").toPath())
    must(SharePaths.inside(one, "l") == null, "link out of the directory")

    val copies = File(cache, SharePaths.COPIES)
    copies.deleteRecursively()
    val context = Context(cache)
    val resolver = context.contentResolver
    fun take(uri: String) = FileDirectory.getAbsolutePath(context, Uri(uri))
    fun copy(uri: String): File {
        val file = File(take(uri)!!)
        must(file.isAbsolute && file.parentFile.parentFile == copies, "not a copy: $uri $file")
        return file
    }

    // every kind of provider, the ones the system Files app hands over among them
    for (uri in listOf(
            "content://com.android.externalstorage.documents/document/primary%3ADownload%2Fa",
            "content://com.android.providers.downloads.documents/document/7",
            "content://com.android.providers.media.documents/document/image%3A7",
            "content://media/external/file/7",
            "content://other.provider/x")) {
        resolver.name = "blob.bin"
        resolver.open = { uri.byteInputStream() }
        val file = copy(uri)
        must(file.name == "blob.bin" && file.readText() == uri, "name and bytes: $uri")
    }
    // several files of one name, each its own copy
    must(copy("content://o/1") != copy("content://o/1"), "two copies")
    resolver.name = "../../s"
    must(copy("content://o/1").name == "s", "traversal")
    resolver.name = null
    must(copy("content://o/1").name.startsWith("FILE_"), "no name")

    // larger than the heap this runs with: copied piece by piece
    val size = 128L * 1024 * 1024
    resolver.name = "big"
    resolver.open = {
        object : InputStream() {
            var left = size
            override fun read(): Int = if (left-- > 0) 0 else -1
            override fun read(b: ByteArray, off: Int, len: Int): Int {
                if (left <= 0) return -1
                val n = minOf(len.toLong(), left).toInt()
                left -= n
                return n
            }
        }
    }
    val big = copy("content://o/big")
    must(big.length() == size, "big")
    big.delete()

    // a copy that fails gives the bare name and leaves nothing
    val broken = object : InputStream() {
        var first = true
        override fun read(): Int = throw IOException("cut")
        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (first) { first = false; return 1 }
            throw IOException("cut")
        }
    }
    val before = copies.list()!!.size
    for (open in listOf<() -> InputStream?>(
            { null }, { throw SecurityException("no") }, { broken })) {
        resolver.name = "/storage/emulated/0/Download/blob.bin"
        resolver.open = open
        must(take("content://o/1") == "blob.bin", "failed copy")
    }
    must(copies.list()!!.size == before, "left behind")

    resolver.open = { "x".byteInputStream() }
    must(take("file:///proc/self/environ") == null, "file uri")
    must(take("content://own.provider/x") == null, "own provider")
    must(take("content://10@own.provider/x") == null, "own provider with a user")

    // only a share reaches Dart, at the launch and while running
    fun handed(intent: Intent): Pair<String?, String?> {
        val plugin = ReceiveSharingIntentPlugin()
        plugin.onAttachedToEngine(
                FlutterPlugin.FlutterPluginBinding(context, object : BinaryMessenger {}))
        var live: String? = null
        plugin.onListen(null, object : EventChannel.EventSink {
            override fun success(event: Any?) { live = event as String? }
        })
        plugin.onAttachedToActivity(object : ActivityPluginBinding {
            override val activity = Activity(intent)
            override fun addOnNewIntentListener(listener: Any) {}
            override fun removeOnNewIntentListener(listener: Any) {}
        })
        var initial: String? = null
        plugin.onMethodCall(MethodCall("getInitialMedia"), object : MethodChannel.Result {
            override fun success(result: Any?) { initial = result as String? }
            override fun notImplemented() {}
        })
        val atLaunch = live
        live = null
        plugin.onNewIntent(intent)
        must(live == atLaunch, "launch and running differ")
        return Pair(initial, live)
    }
    for (link in listOf("im.barechat://login-callback?loginToken=k",
            "im.barechat://chat/r", "matrix:roomid/r:s", "https://matrix.to/#/r")) {
        for (type in listOf(null, "text/plain")) {
            val view = Intent(Intent.ACTION_VIEW, type, Uri(link))
            must(handed(view) == Pair(null, null), "a VIEW was handed on: $link $type")
        }
    }
    val text = handed(Intent(Intent.ACTION_SEND, "text/plain",
            extras = mapOf(Intent.EXTRA_TEXT to "https://a.example/p")))
    for (value in listOf(text.first, text.second)) {
        must(value != null && "path=https://a.example/p" in value && "type=text" in value,
                "shared link: $value")
    }
    println("ok")
}
'''

# Only what FileDirectory.kt may touch: a shortcut through Environment,
# DocumentsContract or MediaStore does not compile here.
# Java, for the constants the plugin imports by name.
JAVA_STUBS = {
    'Bitmap.java': '''
package android.graphics;
public class Bitmap {
    public enum CompressFormat { PNG }
    public boolean compress(CompressFormat format, int quality, java.io.OutputStream out) { return true; }
    public void recycle() {}
}
''',
    'MediaMetadataRetriever.java': '''
package android.media;
public class MediaMetadataRetriever {
    public static final int METADATA_KEY_DURATION = 9;
    public static final int OPTION_CLOSEST_SYNC = 2;
    public void setDataSource(String path) {}
    public String extractMetadata(int key) { return null; }
    public android.graphics.Bitmap getScaledFrameAtTime(long t, int option, int w, int h) { return null; }
    public void release() {}
}
''',
}
STUBS = {
    'Android.kt': '''
package android.os
interface Parcelable
object Build { object VERSION { @JvmField val SDK_INT = 34 } }
''',
    'Intent.kt': '''
package android.content
import android.net.Uri
class Intent(val action: String?, val type: String? = null, val data: Uri? = null,
             private val extras: Map<String, Any> = emptyMap()) {
    val dataString: String? get() = data?.toString()
    fun getStringExtra(name: String) = extras[name] as String?
    fun getStringArrayExtra(name: String): Array<String>? = null
    @Suppress("UNCHECKED_CAST")
    fun <T> getParcelableExtra(name: String): T? = extras[name] as T?
    fun <T> getParcelableExtra(name: String, type: Class<T>): T? = getParcelableExtra(name)
    fun <T> getParcelableArrayListExtra(name: String): java.util.ArrayList<T>? = null
    fun <T> getParcelableArrayListExtra(name: String, type: Class<T>): java.util.ArrayList<T>? = null
    companion object {
        const val ACTION_VIEW = "android.intent.action.VIEW"
        const val ACTION_SEND = "android.intent.action.SEND"
        const val ACTION_SEND_MULTIPLE = "android.intent.action.SEND_MULTIPLE"
        const val EXTRA_STREAM = "android.intent.extra.STREAM"
        const val EXTRA_TEXT = "android.intent.extra.TEXT"
        const val EXTRA_MIME_TYPES = "android.intent.extra.MIME_TYPES"
    }
}
''',
    'Activity.kt': '''
package android.app
class Activity(val intent: android.content.Intent)
''',
    'Json.kt': '''
package org.json
class JSONArray(private val items: List<Any?>) { override fun toString() = items.toString() }
class JSONObject {
    private val map = LinkedHashMap<String, Any?>()
    fun put(name: String, value: Any?): JSONObject { map[name] = value; return this }
    override fun toString() = map.toString()
}
''',
    'FlutterPlugin.kt': '''
package io.flutter.embedding.engine.plugins
interface FlutterPlugin {
    class FlutterPluginBinding(val applicationContext: android.content.Context,
                               val binaryMessenger: io.flutter.plugin.common.BinaryMessenger)
    fun onAttachedToEngine(binding: FlutterPluginBinding)
    fun onDetachedFromEngine(binding: FlutterPluginBinding)
}
''',
    'ActivityAware.kt': '''
package io.flutter.embedding.engine.plugins.activity
interface ActivityPluginBinding {
    val activity: android.app.Activity
    fun addOnNewIntentListener(listener: Any)
    fun removeOnNewIntentListener(listener: Any)
}
interface ActivityAware {
    fun onAttachedToActivity(binding: ActivityPluginBinding)
    fun onDetachedFromActivityForConfigChanges()
    fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding)
    fun onDetachedFromActivity()
}
''',
    'Channels.kt': '''
package io.flutter.plugin.common
interface BinaryMessenger
class MethodCall(val method: String)
class MethodChannel(messenger: BinaryMessenger, name: String) {
    interface Result { fun success(result: Any?); fun notImplemented() }
    interface MethodCallHandler { fun onMethodCall(call: MethodCall, result: Result) }
    fun setMethodCallHandler(handler: MethodCallHandler) {}
}
class EventChannel(messenger: BinaryMessenger, name: String) {
    interface EventSink { fun success(event: Any?) }
    interface StreamHandler {
        fun onListen(arguments: Any?, events: EventSink)
        fun onCancel(arguments: Any?)
    }
    fun setStreamHandler(handler: StreamHandler) {}
}
object PluginRegistry {
    interface NewIntentListener { fun onNewIntent(intent: android.content.Intent): Boolean }
}
''',
    'Context.kt': '''
package android.content
import android.content.pm.PackageManager
import java.io.File
class Context(val cacheDir: File) {
    val packageName = "own"
    val packageManager = PackageManager()
    val contentResolver = ContentResolver()
}
''',
    'ContentResolver.kt': '''
package android.content
import android.database.Cursor
import android.net.Uri
import java.io.InputStream
class ContentResolver {
    var name: String? = null
    var open: () -> InputStream? = { null }
    fun query(uri: Uri, projection: Array<String>, selection: String?, args: Array<String>?,
              order: String?): Cursor? = Cursor(name)
    fun openInputStream(uri: Uri): InputStream? = open()
    fun getType(uri: Uri): String? = null
}
''',
    'PackageManager.kt': '''
package android.content.pm
class ProviderInfo(val packageName: String)
class PackageManager {
    fun resolveContentProvider(authority: String, flags: Int): ProviderInfo? =
            ProviderInfo(if (authority == "own.provider") "own" else "other")
}
''',
    'Cursor.kt': '''
package android.database
class Cursor(private val name: String?) : java.io.Closeable {
    fun moveToFirst() = true
    fun getColumnIndexOrThrow(column: String) = 0
    fun getString(index: Int): String? = name
    override fun close() {}
}
''',
    'Uri.kt': '''
package android.net
class Uri(private val value: String) : android.os.Parcelable {
    override fun toString() = value
    private val uri = java.net.URI(value.substringBefore('#'))
    val scheme: String? = uri.scheme
    val authority: String? = uri.authority
}
''',
    'Log.kt': '''
package android.util
object Log { fun w(tag: String, message: String, error: Throwable? = null) = 0 }
''',
    'MimeTypeMap.kt': '''
package android.webkit
class MimeTypeMap {
    fun getExtensionFromMimeType(type: String): String? = null
    companion object { fun getSingleton() = MimeTypeMap() }
}
''',
}


def jar(name):
    cache = Path(os.environ.get('GRADLE_USER_HOME', Path.home() / '.gradle'))
    found = sorted(cache.glob(f'caches/modules-2/files-2.1/*/{name}/*/*/{name}-*.jar'))
    found = [p for p in found if not p.name.endswith(('-sources.jar', '-javadoc.jar'))]
    return found[-1] if found else None


class SharePathsTest(unittest.TestCase):
    def test_names_and_paths(self):
        names = ['kotlin-compiler-embeddable', 'kotlin-stdlib', 'kotlin-reflect',
                 'kotlin-script-runtime', 'kotlin-daemon-embeddable', 'trove4j',
                 'kotlinx-coroutines-core-jvm', 'annotations']
        jars = {n: jar(n) for n in names}
        if not shutil.which('java') or not shutil.which('javac') or not all(jars.values()):
            self.skipTest('no Kotlin compiler on this host')
        classpath = os.pathsep.join(str(j) for j in jars.values())
        # the cases read files, and nothing under /dev is readable
        parent = '/tmp' if tempfile.gettempdir().startswith('/dev/') else None
        with tempfile.TemporaryDirectory(dir=parent) as tmp:
            tmp = Path(tmp)
            (tmp / 'Cases.kt').write_text(CASES, encoding='utf-8')
            for name, code in {**STUBS, **JAVA_STUBS}.items():
                (tmp / name).write_text(code, encoding='utf-8')
            java = subprocess.run(['javac', '-d', str(tmp / 'out'),
                                   *(str(tmp / name) for name in JAVA_STUBS)],
                                  capture_output=True, text=True, timeout=300)
            self.assertEqual(java.returncode, 0, java.stderr)
            build = subprocess.run(
                ['java', '-cp', classpath, 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
                 '-no-stdlib', '-no-reflect', '-classpath',
                 os.pathsep.join([str(jars['kotlin-stdlib']), str(tmp / 'out')]),
                 '-d', str(tmp / 'out'), *map(str, SOURCES), str(tmp / 'Cases.kt'),
                 *(str(tmp / name) for name in STUBS)],
                capture_output=True, text=True, timeout=600)
            self.assertEqual(build.returncode, 0, build.stderr)
            run = subprocess.run(
                ['java', '-Xmx48m', '-cp', os.pathsep.join([str(tmp / 'out'), str(jars['kotlin-stdlib'])]),
                 'CasesKt', str(tmp)], capture_output=True, text=True, timeout=120)
            self.assertEqual(run.stdout.strip(), 'ok', run.stderr)


if __name__ == '__main__':
    unittest.main()
