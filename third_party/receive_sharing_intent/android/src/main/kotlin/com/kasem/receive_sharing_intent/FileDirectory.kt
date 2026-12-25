package com.kasem.receive_sharing_intent

import android.content.ContentUris
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import java.io.File
import java.io.FileOutputStream
import java.util.*
import android.webkit.MimeTypeMap
import android.util.Log


object FileDirectory {

    /**
     * Get a file path from a Uri. This will get the the path for Storage Access
     * Framework Documents, as well as the _data field for the MediaStore and
     * other file-based ContentProviders.
     *
     * @param context The context.
     * @param uri The Uri to query.
     * @author paulburke
     */
    fun getAbsolutePath(context: Context, uri: Uri): String? {
        // BareChat patch: only what another app's provider hands over. A
        // file:// Uri names a path of the sender's choosing, and a provider of
        // this app's own would read this app's own files.
        if (!"content".equals(uri.scheme, ignoreCase = true) || isOwnProvider(context, uri)) {
            Log.w("FileDirectory", "A shared Uri was refused")
            return null
        }
        val path = resolvePath(context, uri) ?: return null
        val info = context.applicationInfo
        // the app's directory on each storage volume is the parent of files/ and cache/
        val external = (context.getExternalFilesDirs(null) + context.externalCacheDirs)
                .mapNotNull { it?.parentFile }
        val own = listOfNotNull(info.dataDir, info.deviceProtectedDataDir).map { File(it) } +
                external + context.obbDirs.filterNotNull()
        if (!SharePaths.readable(path, own, File(context.cacheDir, SharePaths.COPIES))) {
            Log.w("FileDirectory", "A shared path was refused")
            return null
        }
        return path
    }

    private fun isOwnProvider(context: Context, uri: Uri): Boolean {
        // "user@authority" reaches the same provider
        val authority = uri.authority?.substringAfterLast('@') ?: return true
        val provider = context.packageManager.resolveContentProvider(authority, 0)
        return provider?.packageName == context.packageName
    }

    private fun resolvePath(context: Context, uri: Uri): String? {

        // DocumentProvider
        if (DocumentsContract.isDocumentUri(context, uri)) {
            // ExternalStorageProvider
            if (isExternalStorageDocument(uri)) {
                val docId = DocumentsContract.getDocumentId(uri)
                val split = docId.split(":".toRegex()).dropLastWhile { it.isEmpty() }.toTypedArray()
                val type = split[0]

                return if ("primary".equals(type, ignoreCase = true)) {
                    Environment.getExternalStorageDirectory().toString() + "/" + split[1]
                } else {
                    getDataColumn(context, uri, null, null)
                }
            } else if (isDownloadsDocument(uri)) {
                return try {
                    val id = DocumentsContract.getDocumentId(uri)
                    val contentUri = ContentUris.withAppendedId(
                            Uri.parse("content://downloads/public_downloads"), java.lang.Long.valueOf(id))

                    getDataColumn(context, contentUri, null, null)
                } catch (exception: Exception) {
                    getDataColumn(context, uri, null, null)
                }
            } else if (isMediaDocument(uri)) {
                val docId = DocumentsContract.getDocumentId(uri)
                val split = docId.split(":".toRegex()).dropLastWhile { it.isEmpty() }.toTypedArray()
                val type = split[0]

                var contentUri: Uri? = null
                when (type) {
                    "image" -> contentUri = MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                    "video" -> contentUri = MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                    "audio" -> contentUri = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
                }

                if (contentUri == null) return null

                val selection = "_id=?"
                val selectionArgs = arrayOf(split[1])
                return getDataColumn(context, contentUri, selection, selectionArgs)
            }// MediaProvider
            // DownloadsProvider
        } else if ("content".equals(uri.scheme, ignoreCase = true)) {
            return getDataColumn(context, uri, null, null)
        }

        return uri.path
    }

    /**
     * Get the value of the data column for this Uri. This is useful for
     * MediaStore Uris, and other file-based ContentProviders.
     *
     * @param context The context.
     * @param uri The Uri to query.
     * @param selection (Optional) Filter used in the query.
     * @param selectionArgs (Optional) Selection arguments used in the query.
     * @return The value of the _data column, which is typically a file path.
     */
    private fun getDataColumn(context: Context, uri: Uri, selection: String?,
                              selectionArgs: Array<String>?): String? {

        if (uri.authority != null) {
            var cursor: Cursor? = null
            val column = "_display_name"
            val projection = arrayOf(column)
            var targetFile: File? = null
            try {
                cursor = context.contentResolver.query(uri, projection, selection, selectionArgs, null)
                if (cursor != null && cursor.moveToFirst()) {
                    val columnIndex = cursor.getColumnIndexOrThrow(column)
                    val fileName = SharePaths.baseName(cursor.getString(columnIndex))
                    if (fileName != null) {
                        targetFile = SharePaths.inside(SharePaths.freshDir(context.cacheDir), fileName)
                    }
                }
            } catch (exception: SecurityException) {
                // BareChat patch (REQ-MEDIA-041, upstream
                // github.com/KasemJaffer/receive_sharing_intent#173): a
                // share-sheet-granted read permission for an
                // EXTRA_STREAM content:// Uri is not reliably available
                // yet at this point in the very earliest, cold-launch
                // path — attaching the FlutterEngine to the newly
                // created Activity, before any of the host app's own
                // code runs — and this query would otherwise throw here
                // uncaught, crashing the whole app on activity launch
                // (fatal for the user: selecting the app from the real
                // Android share sheet). Degrade to "can't read this
                // file's display name" instead of crashing; the
                // fallback below still produces a usable target file.
                Log.w("FileDirectory", "No permission to query display name for $uri", exception)
            } finally {
                cursor?.close()
            }

            if (targetFile == null) {
                val mimeType = try {
                    context.contentResolver.getType(uri)
                } catch (exception: SecurityException) {
                    Log.w("FileDirectory", "No permission to query mime type for $uri", exception)
                    null
                }
                val prefix = with(mimeType ?: "") {
                    when {
                        startsWith("image") -> "IMG"
                        startsWith("video") -> "VID"
                        else -> "FILE"
                    }
                }
                val type = MimeTypeMap.getSingleton().getExtensionFromMimeType(mimeType)
                targetFile = File(SharePaths.freshDir(context.cacheDir), "${prefix}_${Date().time}.$type")
            }

            return try {
                context.contentResolver.openInputStream(uri)?.use { input ->
                    FileOutputStream(targetFile).use { fileOut ->
                        input.copyTo(fileOut)
                    }
                }
                targetFile.path
            } catch (exception: SecurityException) {
                // Same reasoning as above: if the permission genuinely
                // isn't available for this Uri at all, surface "this
                // one shared file couldn't be read" (null path, handled
                // by this plugin's own JSON assembly) rather than
                // crashing the app.
                Log.w("FileDirectory", "No permission to read content for $uri", exception)
                null
            }
        }

        var cursor: Cursor? = null
        val column = "_data"
        val projection = arrayOf(column)

        try {
            cursor = context.contentResolver.query(uri, projection, selection, selectionArgs, null)
            if (cursor != null && cursor.moveToFirst()) {
                val columnIndex = cursor.getColumnIndexOrThrow(column)
                return cursor.getString(columnIndex)
            }
        } catch (exception: SecurityException) {
            // BareChat patch (REQ-MEDIA-041): see the authority-based
            // branch above for the full rationale.
            Log.w("FileDirectory", "No permission to query data column for $uri", exception)
        } finally {
            cursor?.close()
        }
        return null
    }


    /**
     * @param uri The Uri to check.
     * @return Whether the Uri authority is ExternalStorageProvider.
     */
    fun isExternalStorageDocument(uri: Uri): Boolean {
        return "com.android.externalstorage.documents" == uri.authority
    }

    /**
     * @param uri The Uri to check.
     * @return Whether the Uri authority is DownloadsProvider.
     */
    fun isDownloadsDocument(uri: Uri): Boolean {
        return "com.android.providers.downloads.documents" == uri.authority
    }

    /**
     * @param uri The Uri to check.
     * @return Whether the Uri authority is MediaProvider.
     */
    fun isMediaDocument(uri: Uri): Boolean {
        return "com.android.providers.media.documents" == uri.authority
    }
}