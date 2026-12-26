package com.kasem.receive_sharing_intent

import android.content.Context
import android.net.Uri
import android.util.Log
import android.webkit.MimeTypeMap
import java.util.Date

object FileDirectory {

    /**
     * BareChat patch: the copy of what another app's provider hands over, made
     * under `cacheDir/shared_in`. No Uri is turned into a path of the file
     * behind it: the grant opens the Uri, not the path.
     *
     * Null when the Uri is refused: a file:// Uri names a path of the sender's
     * choosing, and a provider of this app's own would read this app's own
     * files. When it cannot be copied, the bare file name, which is no path, so
     * the Dart side reports the file as unreadable.
     */
    fun getAbsolutePath(context: Context, uri: Uri): String? {
        if (!"content".equals(uri.scheme, ignoreCase = true) || isOwnProvider(context, uri)) {
            Log.w("FileDirectory", "A shared Uri was refused")
            return null
        }
        val name = displayName(context, uri)
        return try {
            SharePaths.copyIn(context.cacheDir, name, fallbackName(context, uri)) {
                context.contentResolver.openInputStream(uri)
            }.path
        } catch (exception: Exception) {
            Log.w("FileDirectory", "A shared file could not be copied", exception)
            SharePaths.baseName(name) ?: "file"
        }
    }

    private fun isOwnProvider(context: Context, uri: Uri): Boolean {
        // "user@authority" reaches the same provider
        val authority = uri.authority?.substringAfterLast('@') ?: return true
        val provider = context.packageManager.resolveContentProvider(authority, 0)
        return provider?.packageName == context.packageName
    }

    // Both queries may throw: the read grant is not always there yet on a cold
    // launch (REQ-MEDIA-041, upstream receive_sharing_intent#173), and a
    // provider may not answer them at all.
    private fun displayName(context: Context, uri: Uri): String? = try {
        context.contentResolver.query(uri, arrayOf("_display_name"), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(it.getColumnIndexOrThrow("_display_name")) else null
        }
    } catch (exception: Exception) {
        Log.w("FileDirectory", "No display name for a shared file", exception)
        null
    }

    private fun fallbackName(context: Context, uri: Uri): String {
        val mimeType = try {
            context.contentResolver.getType(uri)
        } catch (exception: Exception) {
            Log.w("FileDirectory", "No mime type for a shared file", exception)
            null
        }
        val prefix = when {
            mimeType?.startsWith("image") == true -> "IMG"
            mimeType?.startsWith("video") == true -> "VID"
            else -> "FILE"
        }
        val extension = mimeType?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) }
        return "${prefix}_${Date().time}" + (extension?.let { ".$it" } ?: "")
    }
}
