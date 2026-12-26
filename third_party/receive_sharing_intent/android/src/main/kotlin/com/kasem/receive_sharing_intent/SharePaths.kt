package com.kasem.receive_sharing_intent

import java.io.File
import java.util.UUID

/**
 * BareChat patch: where a shared file is copied and which paths may be handed
 * on. The sender chooses the name and the Uri, so neither is taken as it is.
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
     * Whether a path someone else named may be handed on: absolute, and once
     * links and dots are resolved not in the app's own directories, the copies
     * made here aside; not under /proc or /dev; and not something that exists
     * but is no regular file (reading a pipe or a device never ends).
     */
    fun readable(path: String, own: List<File>, copies: File): Boolean {
        if (!File(path).isAbsolute) return false
        val file = File(path).canonicalFile
        val real = file.path
        if (listOf(path, real).any { it.startsWith("/proc/") || it.startsWith("/dev/") }) return false
        if (file.exists() && !file.isFile) return false
        fun under(root: File): Boolean {
            val r = root.canonicalPath
            return real == r || real.startsWith(r + File.separator)
        }
        return under(copies) || own.none { under(it) }
    }
}
