package com.internal.noadoffice.no_ad_office

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.charset.Charset
import java.util.Locale
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val NATIVE_CHANNEL = "com.internal.noadoffice/native"
        private const val LEGACY_MEDIA_STORE_CHANNEL = "com.internal.noadoffice/media_store"
        private const val LEGACY_FILE_OPENER_CHANNEL = "no_ad_office/file_opener"
        private const val REQ_MANAGE_STORAGE = 9001
        private const val REQ_READ_STORAGE = 9002
        private const val REQ_PICK_DOCUMENT = 9003
        private const val SHARED_DIR_NAME = "shared"
        private const val SHARED_DIR_MAX_BYTES = 256L * 1024 * 1024
    }

    private val ioExecutor = Executors.newSingleThreadExecutor()
    private var nativeChannel: MethodChannel? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingPickResult: MethodChannel.Result? = null
    private val intentLock = Any()
    private var dartReadyForExternalIntents = false
    private var pendingInitialFile: Map<String, Any>? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncomingIntent(intent, notifyFlutter = false)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent, notifyFlutter = true)
    }

    override fun onDestroy() {
        ioExecutor.shutdown()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        val channel = MethodChannel(messenger, NATIVE_CHANNEL)
        nativeChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "queryDocuments" -> {
                    val extensions = call.argument<List<String>>("extensions") ?: emptyList()
                    ioExecutor.execute {
                        try {
                            val docs = queryDocuments(extensions)
                            runOnUiThread { result.success(docs) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("QUERY_FAILED", e.message, null) }
                        }
                    }
                }
                "getAppDocumentsDir" -> {
                    result.success(filesDir.absolutePath)
                }
                "getExternalStorageDirs" -> {
                    val dirs = getExternalFilesDirs(null)
                        ?.filterNotNull()
                        ?.map { it.absolutePath }
                        ?: emptyList()
                    result.success(dirs)
                }
                "isStoragePermissionGranted" -> {
                    result.success(isStoragePermissionGranted())
                }
                "getStoragePermissionDiagnostics" -> {
                    val manageStatus = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        if (Environment.isExternalStorageManager()) "granted" else "denied"
                    } else {
                        "not_applicable(API<30)"
                    }
                    val readGranted = ContextCompat.checkSelfPermission(
                        this,
                        Manifest.permission.READ_EXTERNAL_STORAGE,
                    ) == PackageManager.PERMISSION_GRANTED
                    result.success(
                        mapOf(
                            "manageExternalStorage" to manageStatus,
                            "readExternalStorage" to if (readGranted) "granted" else "denied",
                            "sdkInt" to Build.VERSION.SDK_INT,
                        ),
                    )
                }
                "requestStoragePermission" -> {
                    requestStoragePermission(result)
                }
                "openAppSettings" -> {
                    openAppSettings()
                    result.success(true)
                }
                "decodeGbk" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    if (bytes == null) {
                        result.success("")
                    } else {
                        ioExecutor.execute {
                            try {
                                val charset = try {
                                    Charset.forName("GB18030")
                                } catch (_: Exception) {
                                    Charset.forName("GBK")
                                }
                                val decoded = String(bytes, charset)
                                runOnUiThread { result.success(decoded) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("DECODE_FAILED", e.message, null) }
                            }
                        }
                    }
                }
                "consumeInitialIntentFile" -> {
                    val file = synchronized(intentLock) {
                        dartReadyForExternalIntents = true
                        val current = pendingInitialFile
                        pendingInitialFile = null
                        current
                    }
                    result.success(file)
                }
                "pickDocument" -> {
                    val mimeTypes = call.argument<List<String>>("mimeTypes") ?: emptyList()
                    pickDocument(mimeTypes, result)
                }
                "openExternal" -> {
                    val path = call.argument<String>("path")
                    val name = call.argument<String>("name")
                    if (path.isNullOrBlank()) {
                        result.success(false)
                    } else {
                        ioExecutor.execute {
                            val target = prepareSharedCopy(path, name)
                            runOnUiThread {
                                val ok = target != null && launchExternalChooser(target, name)
                                result.success(ok)
                            }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }

        // Backwards-compatible aliases.
        MethodChannel(messenger, LEGACY_MEDIA_STORE_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "queryDocuments") {
                val extensions = call.argument<List<String>>("extensions") ?: emptyList()
                ioExecutor.execute {
                    try {
                        val docs = queryDocuments(extensions)
                        runOnUiThread { result.success(docs) }
                    } catch (e: Exception) {
                        runOnUiThread { result.error("QUERY_FAILED", e.message, null) }
                    }
                }
            } else {
                result.notImplemented()
            }
        }

        MethodChannel(messenger, LEGACY_FILE_OPENER_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "openExternal") {
                val path = call.argument<String>("path")
                val name = call.argument<String>("name")
                if (path.isNullOrBlank()) {
                    result.success(false)
                } else {
                    ioExecutor.execute {
                        val target = prepareSharedCopy(path, name)
                        runOnUiThread {
                            val ok = target != null && launchExternalChooser(target, name)
                            result.success(ok)
                        }
                    }
                }
            } else {
                result.notImplemented()
            }
        }
    }

    private fun isStoragePermissionGranted(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.READ_EXTERNAL_STORAGE,
            ) == PackageManager.PERMISSION_GRANTED
        }
    }

    @Suppress("DEPRECATION")
    private fun requestStoragePermission(result: MethodChannel.Result) {
        if (isStoragePermissionGranted()) {
            result.success(true)
            return
        }
        pendingPermissionResult?.success(false)
        pendingPermissionResult = result

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val intent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION).apply {
                    data = Uri.parse("package:$packageName")
                }
                startActivityForResult(intent, REQ_MANAGE_STORAGE)
            } catch (_: Exception) {
                try {
                    val fallback = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
                    startActivityForResult(fallback, REQ_MANAGE_STORAGE)
                } catch (_: Exception) {
                    pendingPermissionResult = null
                    result.success(false)
                }
            }
        } else {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE),
                REQ_READ_STORAGE,
            )
        }
    }

    @Suppress("DEPRECATION")
    private fun pickDocument(mimeTypes: List<String>, result: MethodChannel.Result) {
        pendingPickResult?.success(null)
        pendingPickResult = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                if (mimeTypes.isNotEmpty() && !mimeTypes.contains("*/*")) {
                    putExtra(Intent.EXTRA_MIME_TYPES, mimeTypes.toTypedArray())
                }
            }
            startActivityForResult(intent, REQ_PICK_DOCUMENT)
        } catch (_: Exception) {
            pendingPickResult = null
            result.success(null)
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQ_MANAGE_STORAGE) {
            val cb = pendingPermissionResult
            pendingPermissionResult = null
            cb?.success(isStoragePermissionGranted())
            return
        }
        if (requestCode == REQ_PICK_DOCUMENT) {
            val cb = pendingPickResult
            pendingPickResult = null
            val uri = if (resultCode == RESULT_OK) data?.data else null
            if (uri == null) {
                cb?.success(null)
            } else {
                ioExecutor.execute {
                    val resolved = resolveUriToLocalFile(uri)
                    runOnUiThread { cb?.success(resolved) }
                }
            }
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (requestCode == REQ_READ_STORAGE) {
            val cb = pendingPermissionResult
            pendingPermissionResult = null
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            cb?.success(granted)
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    private fun openAppSettings() {
        try {
            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:$packageName")
            }
            startActivity(intent)
        } catch (_: Exception) {
            // Best-effort only.
        }
    }

    /**
     * Copies a document into `cacheDir/shared` off the UI thread so FileProvider
     * can expose it safely to external CAD/document viewer apps.
     */
    private fun prepareSharedCopy(path: String, name: String?): File? {
        val source = File(path)
        if (!source.exists() || !source.canRead()) return null
        val displayName = (name ?: source.name).ifBlank { source.name }
        val shared = File(cacheDir, SHARED_DIR_NAME)
        if (!shared.exists() && !shared.mkdirs()) return null
        pruneSharedDir(shared)

        val target = File(shared, sanitizeFileName(displayName))
        return try {
            if (target.canonicalPath != source.canonicalPath) {
                source.inputStream().use { input ->
                    target.outputStream().use { output -> input.copyTo(output) }
                }
            }
            target
        } catch (_: IOException) {
            null
        }
    }

    private fun launchExternalChooser(target: File, name: String?): Boolean {
        val uri = try {
            FileProvider.getUriForFile(this, "$packageName.fileprovider", target)
        } catch (_: IllegalArgumentException) {
            return false
        }

        val displayName = (name ?: target.name).ifBlank { target.name }
        val ext = displayName.substringAfterLast('.', "").lowercase(Locale.ROOT)
        val mime = mimeTypeFor(ext)

        val viewIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mime)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

        var resolved = packageManager.queryIntentActivities(viewIntent, 0)
        if (resolved.isEmpty()) {
            viewIntent.setDataAndType(uri, "application/octet-stream")
            resolved = packageManager.queryIntentActivities(viewIntent, 0)
            if (resolved.isEmpty()) return false
        }

        for (info in resolved) {
            grantUriPermission(
                info.activityInfo.packageName,
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
        }

        val chooser = Intent.createChooser(viewIntent, "选择打开方式").apply {
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

        return try {
            startActivity(chooser)
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }

    private fun mimeTypeFor(ext: String): String = when (ext) {
        "dwg", "dwt", "dws" -> "image/vnd.dwg"
        "dxf" -> "image/vnd.dxf"
        "dwf", "dwfx" -> "model/vnd.dwf"
        "dgn" -> "image/vnd.dgn"
        "ifc" -> "application/x-step"
        "step", "stp" -> "model/step"
        "iges", "igs" -> "model/iges"
        "stl" -> "model/stl"
        "obj" -> "model/obj"
        "pdf" -> "application/pdf"
        else -> "application/octet-stream"
    }

    private fun sanitizeFileName(name: String): String {
        val cleaned = name.replace(Regex("[/\\\\:*?\"<>|\u0000]"), "_").trim()
        return if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") "drawing" else cleaned
    }

    private fun pruneSharedDir(dir: File) {
        val files = dir.listFiles() ?: return
        var total = files.sumOf { it.length() }
        if (total <= SHARED_DIR_MAX_BYTES) return
        for (file in files.sortedBy { it.lastModified() }) {
            val size = file.length()
            if (file.delete()) total -= size
            if (total <= SHARED_DIR_MAX_BYTES / 2) break
        }
    }

    private fun handleIncomingIntent(intent: Intent?, notifyFlutter: Boolean) {
        if (intent == null || intent.action != Intent.ACTION_VIEW) return
        val uri = intent.data ?: return

        ioExecutor.execute {
            val resolved = resolveUriToLocalFile(uri) ?: return@execute
            val shouldPushNow = synchronized(intentLock) {
                if ((notifyFlutter || dartReadyForExternalIntents) && nativeChannel != null) {
                    true
                } else {
                    pendingInitialFile = resolved
                    false
                }
            }
            if (shouldPushNow) {
                runOnUiThread {
                    nativeChannel?.invokeMethod("onExternalFileOpened", resolved)
                }
            }
        }
    }

    private fun resolveUriToLocalFile(uri: Uri): Map<String, Any>? {
        return try {
            if (uri.scheme == "file") {
                val path = uri.path ?: return null
                val file = File(path)
                if (!file.exists()) return null
                mapOf(
                    "path" to file.absolutePath,
                    "name" to file.name,
                    "isTemporary" to false,
                )
            } else {
                val displayName = queryDisplayName(uri)
                    ?: uri.lastPathSegment?.substringAfterLast('/')
                    ?: "document"
                val safeName = sanitizeFileName(displayName)
                val incomingDir = File(cacheDir, "incoming").apply { mkdirs() }
                val finalName = "${System.currentTimeMillis()}_$safeName"
                val tmpFile = File(incomingDir, "$finalName.part")
                val outFile = File(incomingDir, finalName)
                contentResolver.openInputStream(uri)?.use { input ->
                    FileOutputStream(tmpFile).use { output ->
                        input.copyTo(output)
                        output.flush()
                        try {
                            output.fd.sync()
                        } catch (_: Exception) {
                            // Best-effort fsync.
                        }
                    }
                } ?: return null
                if (!tmpFile.renameTo(outFile)) {
                    tmpFile.copyTo(outFile, overwrite = true)
                    tmpFile.delete()
                }
                mapOf(
                    "path" to outFile.absolutePath,
                    "name" to displayName,
                    "isTemporary" to true,
                )
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) cursor.getString(idx) else null
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    /**
     * Queries Android's MediaStore "Files" collection on a background thread.
     *
     * CRITICAL FIX: matches BOTH `LOWER(_data) LIKE ?` AND
     * `LOWER(_display_name) LIKE ?` because Android 11+ frequently leaves
     * `_display_name` null or extensionless for non-media documents (PDF,
     * Office, CAD), whereas `_data` holds the full path with extension.
     */
    private fun queryDocuments(extensions: List<String>): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        val lower = extensions
            .map { it.lowercase(Locale.ROOT).trimStart('.') }
            .filter { it.isNotEmpty() }
            .toSet()
        if (lower.isEmpty()) return out

        val collection = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL)
        } else {
            MediaStore.Files.getContentUri("external")
        }

        val projection = arrayOf(
            MediaStore.Files.FileColumns.DISPLAY_NAME,
            MediaStore.Files.FileColumns.SIZE,
            MediaStore.Files.FileColumns.DATE_MODIFIED,
            MediaStore.Files.FileColumns.DATA,
        )

        val dataColName = MediaStore.Files.FileColumns.DATA
        val nameColName = MediaStore.Files.FileColumns.DISPLAY_NAME
        val selectionParts = ArrayList<String>(lower.size * 2)
        val selectionArgs = ArrayList<String>(lower.size * 2)
        for (ext in lower) {
            selectionParts.add("LOWER($dataColName) LIKE ?")
            selectionArgs.add("%.$ext")
            selectionParts.add("LOWER($nameColName) LIKE ?")
            selectionArgs.add("%.$ext")
        }
        val selection = selectionParts.joinToString(" OR ")

        val seenPaths = HashSet<String>()
        contentResolver.query(
            collection,
            projection,
            selection,
            selectionArgs.toTypedArray(),
            "${MediaStore.Files.FileColumns.DATE_MODIFIED} DESC",
        )?.use { cursor ->
            val nameCol = cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.DISPLAY_NAME)
            val sizeCol = cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.SIZE)
            val modCol = cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.DATE_MODIFIED)
            val dataCol = cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.DATA)

            while (cursor.moveToNext()) {
                val path = cursor.getString(dataCol)
                if (path.isNullOrBlank()) continue
                if (!seenPaths.add(path)) continue

                val dot = path.lastIndexOf('.')
                if (dot < 0 || dot == path.length - 1) continue
                val ext = path.substring(dot + 1).lowercase(Locale.ROOT)
                if (!lower.contains(ext)) continue

                val file = File(path)
                val exists = file.exists()
                if (exists && file.isDirectory) continue

                val cursorSize = if (cursor.isNull(sizeCol)) 0L else cursor.getLong(sizeCol)
                // Drop genuinely deleted phantom rows while avoiding false negatives on
                // symlinked or FUSE paths.
                if (!exists && cursorSize == 0L) continue

                val nameFromStore = cursor.getString(nameCol)
                val name = if (!nameFromStore.isNullOrBlank()) {
                    nameFromStore
                } else {
                    path.substringAfterLast('/')
                }
                val size = if (cursorSize > 0L) cursorSize else (if (exists) file.length() else 0L)
                val modSec = if (cursor.isNull(modCol)) 0L else cursor.getLong(modCol)
                val modMs = if (modSec > 0L) modSec * 1000L else (if (exists) file.lastModified() else 0L)

                out.add(
                    mapOf(
                        "path" to path,
                        "name" to name,
                        "ext" to ext,
                        "size" to size,
                        "modified" to modMs,
                    ),
                )
            }
        }
        return out
    }
}
