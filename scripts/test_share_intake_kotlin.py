#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Compiles SharePaths.kt (the share plugin's rules for names and paths) with
the Kotlin compiler the Android build has downloaded, and runs it. Skipped
where that compiler is not there."""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / ('third_party/receive_sharing_intent/android/src/main/kotlin/'
                 'com/kasem/receive_sharing_intent/SharePaths.kt')
CASES = r'''
import com.kasem.receive_sharing_intent.SharePaths
import java.io.File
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

    val app = File(root, "app")
    val cache = File(app, "cache")
    val one = SharePaths.freshDir(cache)
    val two = SharePaths.freshDir(cache)
    must(one != two && one.isDirectory && two.isDirectory, "a directory per transfer")
    must(SharePaths.inside(one, "a") == File(one, "a"), "inside")
    must(SharePaths.inside(one, "..") == null, "parent")
    File(app, "files").mkdirs()
    File(app, "files/s").writeText("s")
    Files.createSymbolicLink(File(one, "l").toPath(), File(app, "files/s").toPath())
    must(SharePaths.inside(one, "l") == null, "link out of the directory")

    val copies = File(cache, SharePaths.COPIES)
    fun readable(path: String) = SharePaths.readable(path, listOf(app), copies)
    must(readable(File(one, "a").path), "own copy")
    must(readable(File(root, "elsewhere/x").path), "another place")
    must(!readable(File(app, "files/s").path), "own file")
    must(!readable("${copies.path}/../../files/s"), "dots")
    must(!readable(File(one, "l").path), "link")
    must(!readable(app.path), "the directory itself")
    must(!readable("files/s"), "relative")
    must(!readable("/proc/self/environ"), "proc")
    must(!readable("/dev/zero"), "device")
    must(!readable(File(root, "elsewhere").apply { mkdirs() }.path), "a directory")
    val pipe = File(root, "elsewhere/pipe")
    must(ProcessBuilder("mkfifo", pipe.path).start().waitFor() == 0, "mkfifo")
    must(!readable(pipe.path), "a pipe")
    println("ok")
}
'''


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
        if not shutil.which('java') or not all(jars.values()):
            self.skipTest('no Kotlin compiler on this host')
        classpath = os.pathsep.join(str(j) for j in jars.values())
        # the cases read files, and nothing under /dev is readable
        parent = '/tmp' if tempfile.gettempdir().startswith('/dev/') else None
        with tempfile.TemporaryDirectory(dir=parent) as tmp:
            tmp = Path(tmp)
            (tmp / 'Cases.kt').write_text(CASES, encoding='utf-8')
            build = subprocess.run(
                ['java', '-cp', classpath, 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
                 '-no-stdlib', '-no-reflect', '-classpath', str(jars['kotlin-stdlib']),
                 '-d', str(tmp / 'out'), str(SOURCE), str(tmp / 'Cases.kt')],
                capture_output=True, text=True, timeout=600)
            self.assertEqual(build.returncode, 0, build.stderr)
            run = subprocess.run(
                ['java', '-cp', os.pathsep.join([str(tmp / 'out'), str(jars['kotlin-stdlib'])]),
                 'CasesKt', str(tmp)], capture_output=True, text=True, timeout=120)
            self.assertEqual(run.stdout.strip(), 'ok', run.stderr)


if __name__ == '__main__':
    unittest.main()
