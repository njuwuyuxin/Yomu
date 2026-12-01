package dev.komganative.komga_native

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.util.ArrayDeque
import java.util.LinkedHashMap
import java.util.concurrent.ExecutorService

/**
 * Android SAF 持久化目录树与零拷贝随机字节读取处理器（LMB-08）。
 *
 * 仅依赖 Android Framework 原生 `DocumentsContract` 与 `ParcelFileDescriptor`，
 * 不引入额外第三方依赖。
 */
class SafExternalRootsHandler(
    private val activity: Activity,
    private val ioExecutor: ExecutorService,
    private val readExecutor: ExecutorService = ioExecutor,
) {
    private class OpenSafFile(
        val pfd: ParcelFileDescriptor,
        val fis: FileInputStream,
        val channel: FileChannel,
    )

    private var pendingPickResult: MethodChannel.Result? = null
    private val fdLock = Any()
    private val openFiles = object : LinkedHashMap<String, OpenSafFile>(4, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, OpenSafFile>?): Boolean {
            if (size > MAX_OPEN_FILES && eldest != null) {
                closeQuietly(eldest.value)
                return true
            }
            return false
        }
    }

    fun closeAll() {
        synchronized(fdLock) {
            for (opened in openFiles.values) {
                closeQuietly(opened)
            }
            openFiles.clear()
        }
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickDirectory" -> startPickDirectory(result)
            "listTree" -> runIo(result) {
                val uriStr = call.argument<String>("uriOrBookmark") ?: return@runIo emptyList<Map<String, Any>>()
                listTree(activity.applicationContext, Uri.parse(uriStr))
            }
            "checkPermission" -> {
                val uriStr = call.argument<String>("uriOrBookmark")
                if (uriStr.isNullOrEmpty()) {
                    result.success(false)
                } else {
                    val target = Uri.parse(uriStr)
                    val ok = activity.contentResolver.persistedUriPermissions.any {
                        it.uri == target && it.isReadPermission
                    }
                    result.success(ok)
                }
            }
            "ensureNomedia" -> runIo(result) {
                val uriStr = call.argument<String>("uriOrBookmark") ?: return@runIo false
                ensureNomedia(activity.applicationContext, Uri.parse(uriStr))
            }
            "fileLength" -> runRead(result) {
                val uriStr = call.argument<String>("uri") ?: return@runRead null
                queryFileLength(activity.applicationContext, Uri.parse(uriStr))
            }
            "readFileRange" -> runRead(result) {
                val uriStr = call.argument<String>("uri") ?: return@runRead null
                val offset = (call.argument<Number>("offset") ?: 0).toLong()
                val length = (call.argument<Number>("length") ?: 0).toInt()
                readFileRange(activity.applicationContext, Uri.parse(uriStr), offset, length)
            }
            "triggerCloudDownload" -> result.success(false)
            "releasePermission" -> {
                closeAll()
                val uriStr = call.argument<String>("uriOrBookmark")
                if (!uriStr.isNullOrEmpty()) {
                    try {
                        val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        activity.contentResolver.releasePersistableUriPermission(Uri.parse(uriStr), flags)
                    } catch (_: Exception) {
                        // 权限已被系统回收时静默忽略。
                    }
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun startPickDirectory(result: MethodChannel.Result) {
        if (pendingPickResult != null) {
            result.success(null)
            return
        }
        pendingPickResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
            )
        }
        @Suppress("DEPRECATION")
        activity.startActivityForResult(intent, REQUEST_OPEN_TREE)
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_OPEN_TREE) return false
        val pending = pendingPickResult
        pendingPickResult = null
        if (pending == null) return true

        val treeUri = if (resultCode == Activity.RESULT_OK) data?.data else null
        if (treeUri == null) {
            pending.success(null)
            return true
        }

        val flags = (data?.flags ?: 0) and
            (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        val takeFlags = if (flags != 0) flags else Intent.FLAG_GRANT_READ_URI_PERMISSION
        try {
            activity.contentResolver.takePersistableUriPermission(treeUri, takeFlags)
        } catch (_: SecurityException) {
            // 仅尝试读权限
            try {
                activity.contentResolver.takePersistableUriPermission(
                    treeUri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
            } catch (_: Exception) {
            }
        }

        val appCtx = activity.applicationContext
        ioExecutor.execute {
            val docId = DocumentsContract.getTreeDocumentId(treeUri)
            val displayName = resolveTreeDisplayName(appCtx, treeUri, docId)
            val hasNomedia = hasDirectChild(appCtx, treeUri, docId, ".nomedia")
            activity.runOnUiThread {
                pending.success(
                    mapOf(
                        "uriOrBookmark" to treeUri.toString(),
                        "displayName" to displayName,
                        "kind" to "androidSaf",
                        "hasNomedia" to hasNomedia,
                    ),
                )
            }
        }
        return true
    }

    private fun <T> runIo(result: MethodChannel.Result, block: () -> T) {
        ioExecutor.execute {
            try {
                val value = block()
                activity.runOnUiThread { result.success(value) }
            } catch (e: SecurityException) {
                activity.runOnUiThread {
                    result.error("PERMISSION_DENIED", e.message ?: "SAF permission denied", null)
                }
            } catch (e: Exception) {
                activity.runOnUiThread {
                    result.error("IO_ERROR", e.message ?: "SAF I/O error", null)
                }
            }
        }
    }

    /**
     * 页图/长度读取走独立的线程池：整棵大目录的 `listTree` 可能占用扫描线程很久，
     * 之前两者共用一个单线程执行器，扫描期间翻页会被一直排队（表现为"打不开"）。
     */
    private fun <T> runRead(result: MethodChannel.Result, block: () -> T) {
        readExecutor.execute {
            try {
                val value = block()
                activity.runOnUiThread { result.success(value) }
            } catch (e: SecurityException) {
                activity.runOnUiThread {
                    result.error("PERMISSION_DENIED", e.message ?: "SAF permission denied", null)
                }
            } catch (e: Exception) {
                activity.runOnUiThread {
                    result.error("IO_ERROR", e.message ?: "SAF read failed", null)
                }
            }
        }
    }

    private fun resolveTreeDisplayName(ctx: Context, treeUri: Uri, docId: String): String {
        val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
        try {
            ctx.contentResolver.query(
                docUri,
                arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst() && !cursor.isNull(0)) {
                    val name = cursor.getString(0)
                    if (!name.isNullOrBlank()) return name
                }
            }
        } catch (_: Exception) {
        }
        return docId.substringAfterLast(':').substringAfterLast('/').ifBlank { "Folder" }
    }

    private fun hasDirectChild(
        ctx: Context,
        treeUri: Uri,
        parentDocId: String,
        targetName: String,
    ): Boolean {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId)
        try {
            ctx.contentResolver.query(
                childrenUri,
                arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    if (!cursor.isNull(0) && cursor.getString(0) == targetName) {
                        return true
                    }
                }
            }
        } catch (_: Exception) {
        }
        return false
    }

    private fun ensureNomedia(ctx: Context, treeUri: Uri): Boolean {
        val rootDocId = DocumentsContract.getTreeDocumentId(treeUri)
        if (hasDirectChild(ctx, treeUri, rootDocId, ".nomedia")) return true
        return try {
            val rootDocUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, rootDocId)
            DocumentsContract.createDocument(
                ctx.contentResolver,
                rootDocUri,
                "application/octet-stream",
                ".nomedia",
            ) != null
        } catch (_: Exception) {
            false
        }
    }

    /**
     * 广度优先枚举整棵子树，并显式返回**完整性**：任何一个子目录 / 条目读失败都会
     * 让 `complete = false`，Dart 侧据此跳过"删除未出现书籍"的清理动作。
     *
     * 返回 `Map{entries, complete, unreadableDirs, depthLimited}`；旧版 Dart 只读数组时
     * 也有兼容路径（见 `ChannelExternalRootsBridge._parseListing`）。
     */
    private fun listTree(ctx: Context, treeUri: Uri): Map<String, Any> {
        val rootDocId = DocumentsContract.getTreeDocumentId(treeUri)
        val out = ArrayList<Map<String, Any>>()
        val queue = ArrayDeque<Pair<String, String>>()
        val visited = HashSet<String>()
        val unreadable = intArrayOf(0)
        visited.add(rootDocId)
        queue.addLast(rootDocId to "")

        while (queue.isNotEmpty()) {
            val (parentDocId, prefix) = queue.removeFirst()
            readDirectoryChildren(ctx, treeUri, parentDocId, prefix, out, queue, visited, unreadable)
        }
        return mapOf(
            "entries" to out,
            "complete" to (unreadable[0] == 0),
            "unreadableDirs" to unreadable[0],
            "depthLimited" to false,
        )
    }

    /**
     * 单层枚举目录条目并在关闭当前 `Cursor` 后再进入队列中的子目录，
     * 避免深层/大目录树下多个 `CursorWindow` 同时占用配额导致老设备子树丢失；
     * 同时改用列名索引并按单行隔离异常，避免单条异常中断同目录剩余条目。
     */
    private fun readDirectoryChildren(
        ctx: Context,
        treeUri: Uri,
        parentDocId: String,
        prefix: String,
        out: MutableList<Map<String, Any>>,
        queue: ArrayDeque<Pair<String, String>>,
        visited: MutableSet<String>,
        unreadable: IntArray,
    ) {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
        )
        try {
            ctx.contentResolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
                val docIdIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                val nameIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                val mimeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
                val sizeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
                val mtimeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                if (docIdIdx < 0 || nameIdx < 0) {
                    Log.w(TAG, "Missing required SAF columns for $parentDocId")
                    unreadable[0]++
                    return
                }
                while (cursor.moveToNext()) {
                    try {
                        val docId = safeString(cursor, docIdIdx) ?: continue
                        val name = safeString(cursor, nameIdx) ?: continue
                        if (name.isEmpty() || name.startsWith(".") || name == "__MACOSX") continue
                        val mime = safeString(cursor, mimeIdx) ?: ""
                        val size = safeLong(cursor, sizeIdx)
                        val mtime = safeLong(cursor, mtimeIdx)
                        val isDir = mime == DocumentsContract.Document.MIME_TYPE_DIR
                        val relPath = if (prefix.isEmpty()) name else "$prefix/$name"
                        val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                        out.add(
                            mapOf(
                                "uri" to docUri.toString(),
                                "relativePath" to relPath,
                                "name" to name,
                                "isDirectory" to isDir,
                                "sizeBytes" to size,
                                "lastModifiedMs" to mtime,
                                "isCloudPlaceholder" to false,
                            ),
                        )
                        if (isDir && visited.add(docId)) {
                            queue.addLast(docId to relPath)
                        }
                    } catch (rowErr: Exception) {
                        unreadable[0]++
                        Log.w(TAG, "Skip unreadable SAF entry under $prefix: ${rowErr.message}")
                    }
                }
            }
        } catch (dirErr: Exception) {
            // 单个不可读子目录跳过，不阻断整棵树扫描，但必须标记"不完整"。
            unreadable[0]++
            Log.w(TAG, "Skip unreadable SAF directory $prefix: ${dirErr.message}")
        }
    }

    private fun safeString(cursor: Cursor, index: Int): String? {
        if (index < 0 || cursor.isNull(index)) return null
        return cursor.getString(index)
    }

    private fun safeLong(cursor: Cursor, index: Int): Long {
        if (index < 0 || cursor.isNull(index)) return 0L
        return try {
            cursor.getLong(index)
        } catch (_: Exception) {
            cursor.getString(index)?.toLongOrNull() ?: 0L
        }
    }

    private fun acquireFileLocked(ctx: Context, uri: Uri): OpenSafFile? {
        val key = uri.toString()
        openFiles[key]?.let { return it }
        val pfd = ctx.contentResolver.openFileDescriptor(uri, "r") ?: return null
        return try {
            val fis = FileInputStream(pfd.fileDescriptor)
            val opened = OpenSafFile(pfd, fis, fis.channel)
            openFiles[key] = opened
            opened
        } catch (e: Exception) {
            try {
                pfd.close()
            } catch (_: Exception) {
            }
            throw e
        }
    }

    private fun evictFileLocked(uri: Uri) {
        openFiles.remove(uri.toString())?.let { closeQuietly(it) }
    }

    private fun closeQuietly(opened: OpenSafFile) {
        try {
            opened.fis.close()
        } catch (_: Exception) {
        }
        try {
            opened.pfd.close()
        } catch (_: Exception) {
        }
    }

    private fun queryFileLength(ctx: Context, uri: Uri): Long? {
        synchronized(fdLock) {
            for (attempt in 0 until 2) {
                val opened = acquireFileLocked(ctx, uri) ?: return null
                try {
                    val statSize = opened.pfd.statSize
                    if (statSize >= 0) return statSize
                    return opened.channel.size()
                } catch (e: Exception) {
                    evictFileLocked(uri)
                    if (attempt == 1) throw e
                }
            }
            return null
        }
    }

    private fun readFileRange(ctx: Context, uri: Uri, offset: Long, length: Int): ByteArray? {
        if (length <= 0) return ByteArray(0)
        synchronized(fdLock) {
            for (attempt in 0 until 2) {
                val opened = acquireFileLocked(ctx, uri) ?: return null
                try {
                    val buf = ByteBuffer.allocate(length)
                    var pos = offset
                    while (buf.hasRemaining()) {
                        val read = opened.channel.read(buf, pos)
                        if (read <= 0) break
                        pos += read
                    }
                    val actual = buf.position()
                    return if (actual == length) buf.array() else buf.array().copyOf(actual)
                } catch (e: Exception) {
                    evictFileLocked(uri)
                    if (attempt == 1) throw e
                }
            }
            return null
        }
    }

    companion object {
        const val CHANNEL = "yomu/external_roots"
        private const val TAG = "SafExternalRoots"
        private const val REQUEST_OPEN_TREE = 1043
        private const val MAX_OPEN_FILES = 4
    }
}
