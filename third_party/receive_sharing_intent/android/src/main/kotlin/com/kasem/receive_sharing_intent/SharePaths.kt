package com.kasem.receive_sharing_intent

import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.util.UUID

/**
 * BareChat patch: where and under what name a shared file is copied. The sender
 * chooses the name, so it is not taken as it is.
 * No Android types: scripts/test_share_intake_kotlin.py compiles and runs it.
 */
object SharePaths {
    const val COPIES = "shared_in"

    /** A file name is at most 255 bytes on the file systems in use. */
    private const val NAME_BYTES = 200

    /**
     * What a share is. Without a file it is text, whatever it claims; with one
     * it is never text, whatever its MIME type: a text/plain file is a file,
     * not a message holding its path.
     */
    fun sharedType(hasFile: Boolean, mimeType: String?): String = when {
        !hasFile -> "text"
        mimeType?.startsWith("image") == true -> "image"
        mimeType?.startsWith("video") == true -> "video"
        else -> "file"
    }

    /** The last component of a sender's name; null when nothing is left to keep. */
    fun baseName(name: String?): String? {
        var last = name?.substringAfterLast('/')?.substringAfterLast('\\')
                ?.replace("\u0000", "") ?: return null
        while (last.toByteArray().size > NAME_BYTES) last = last.drop(1)
        return if (last.isBlank() || last == "." || last == "..") null else last
    }

    /** A new directory of its own for one transfer. */
    fun freshDir(cacheDir: File): File =
            File(File(cacheDir, COPIES), UUID.randomUUID().toString()).apply { mkdirs() }

    /** `name` in `dir`; null when it would resolve anywhere else. */
    fun inside(dir: File, name: String): File? {
        val target = File(dir, name)
        return if (target.canonicalFile.parentFile == dir.canonicalFile) target else null
    }

    /**
     * What `open` gives, written piece by piece into a directory of the
     * transfer's own under `name`, or `fallback` when that leaves nothing.
     * Throws, leaving nothing behind, when it cannot be read whole.
     */
    fun copyIn(cacheDir: File, name: String?, fallback: String, open: () -> InputStream?): File {
        val dir = freshDir(cacheDir)
        try {
            val target = baseName(name)?.let { inside(dir, it) } ?: File(dir, fallback)
            val source = open() ?: throw IOException("nothing to read")
            source.use { input -> FileOutputStream(target).use { input.copyTo(it) } }
            return target
        } catch (exception: Exception) {
            dir.deleteRecursively()
            throw exception
        }
    }
}
