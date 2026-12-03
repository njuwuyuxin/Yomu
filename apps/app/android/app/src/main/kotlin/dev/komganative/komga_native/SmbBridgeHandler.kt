package dev.komganative.komga_native

import android.app.Activity
import com.hierynomus.msdtyp.AccessMask
import com.hierynomus.msfscc.FileAttributes
import com.hierynomus.mserref.NtStatus
import com.hierynomus.mssmb2.SMB2CreateDisposition
import com.hierynomus.mssmb2.SMB2Dialect
import com.hierynomus.mssmb2.SMB2ShareAccess
import com.hierynomus.mssmb2.SMBApiException
import com.hierynomus.smbj.SMBClient
import com.hierynomus.smbj.SmbConfig
import com.hierynomus.smbj.auth.AuthenticationContext
import com.hierynomus.smbj.connection.Connection
import com.hierynomus.smbj.session.Session
import com.hierynomus.smbj.share.DiskShare
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.util.ArrayDeque
import java.util.EnumSet
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit

/**
 * Android 原生 SMB (v2/v3) 桥接处理器（ADR 0012，基于 `com.hierynomus:smbj`）。
 *
 * - 显式限定 SMB 2.0.2 ~ 3.1.1（严禁 SMBv1）；
 * - 按 `rootId` 维护连接池并支持移动端切后台/切网后断线自动静默重连重试 1 次；
 * - 只读共享访问（`GENERIC_READ` + `SMB2ShareAccess.ALL`），原位偏移随机读，绝不整包拷贝。
 */
class SmbBridgeHandler(
    private val activity: Activity,
    private val ioExecutor: ExecutorService,
) {
    private data class PooledShare(
        val key: String,
        val connection: Connection,
        val session: Session,
        val share: DiskShare,
    ) {
        fun closeQuietly() {
            runCatching { share.close() }
            runCatching { session.close() }
            runCatching { connection.close() }
        }
    }

    private data class SmbArgs(
        val rootId: String,
        val host: String,
        val port: Int,
        val shareName: String,
        val domain: String,
        val username: String,
        val password: String,
    ) {
        val poolKey: String
            get() = "$host:$port/$shareName/$domain/$username"
    }

    private val client: SMBClient by lazy {
        SMBClient(
            SmbConfig.builder()
                .withDialects(
                    SMB2Dialect.SMB_2_0_2,
                    SMB2Dialect.SMB_2_1,
                    SMB2Dialect.SMB_3_0,
                    SMB2Dialect.SMB_3_0_2,
                    SMB2Dialect.SMB_3_1_1,
                )
                .withTimeout(15, TimeUnit.SECONDS)
                .withSoTimeout(30, TimeUnit.SECONDS)
                .build(),
        )
    }

    private var clientInitialized = false

    private val pool = ConcurrentHashMap<String, PooledShare>()
    private val poolLock = Any()

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "testConnection" -> runAsync(result) {
                val args = parseArgs(call)
                val remotePath = call.argument<String>("remotePath") ?: "/"
                withShareRetry(args) { share ->
                    val smbDir = toSmbPath(remotePath)
                    if (smbDir.isEmpty()) {
                        share.list("")
                    } else if (!share.folderExists(smbDir)) {
                        throw SmbError("NOT_FOUND", "Remote folder not found: $remotePath")
                    }
                    true
                }
            }
            "listShares" -> runAsync(result) {
                // `smbj` 核心不包含 DCE/RPC srvsvc 枚举，连接验证成功后返回空列表提示用户手动输入共享名。
                val args = parseArgs(call)
                verifyHostAuth(args)
                emptyList<Map<String, Any>>()
            }
            "listDirectory" -> runAsync(result) {
                val args = parseArgs(call)
                val remotePath = call.argument<String>("remotePath") ?: "/"
                val recursive = call.argument<Boolean>("recursive") ?: false
                withShareRetry(args) { share ->
                    listDirectoryEntries(share, remotePath, recursive)
                }
            }
            "fileLength" -> runAsync(result) {
                val args = parseArgs(call)
                val relPath = call.argument<String>("relativePath") ?: ""
                withShareRetry(args) { share ->
                    val smbPath = toSmbPath(relPath)
                    share.openFile(
                        smbPath,
                        EnumSet.of(AccessMask.GENERIC_READ),
                        null,
                        SMB2ShareAccess.ALL,
                        SMB2CreateDisposition.FILE_OPEN,
                        null,
                    ).use { file ->
                        file.fileInformation.standardInformation.endOfFile
                    }
                }
            }
            "readFileRange" -> runAsync(result) {
                val args = parseArgs(call)
                val relPath = call.argument<String>("relativePath") ?: ""
                val offset = (call.argument<Number>("offset") ?: 0).toLong()
                val length = (call.argument<Number>("length") ?: 0).toInt()
                if (length <= 0) {
                    ByteArray(0)
                } else {
                    withShareRetry(args) { share ->
                        val smbPath = toSmbPath(relPath)
                        share.openFile(
                            smbPath,
                            EnumSet.of(AccessMask.GENERIC_READ),
                            null,
                            SMB2ShareAccess.ALL,
                            SMB2CreateDisposition.FILE_OPEN,
                            null,
                        ).use { file ->
                            readExactRange(file, offset, length)
                        }
                    }
                }
            }
            "closeSession" -> runAsync(result) {
                val rootId = call.argument<String>("rootId") ?: ""
                evictRoot(rootId)
                null
            }
            else -> result.notImplemented()
        }
    }

    fun closeAll() {
        synchronized(poolLock) {
            pool.values.forEach { it.closeQuietly() }
            pool.clear()
        }
        if (clientInitialized) {
            runCatching { client.close() }
        }
    }

    private fun smbClient(): SMBClient {
        clientInitialized = true
        return client
    }

    private fun verifyHostAuth(args: SmbArgs) {
        val auth = buildAuth(args)
        smbClient().connect(args.host, args.port).use { conn ->
            conn.authenticate(auth).use {
                // 仅验证握手与 NTLMv2 认证是否通过。
            }
        }
    }

    private fun <T> withShareRetry(args: SmbArgs, block: (DiskShare) -> T): T {
        var attempt = 0
        while (true) {
            attempt++
            try {
                val pooled = acquireShare(args)
                return block(pooled.share)
            } catch (e: SMBApiException) {
                throw mapSmbApiError(e)
            } catch (e: SmbError) {
                throw e
            } catch (e: Exception) {
                evictRoot(args.rootId)
                if (attempt >= 2) {
                    throw mapGenericError(e)
                }
            }
        }
    }

    private fun acquireShare(args: SmbArgs): PooledShare {
        if (args.shareName.isEmpty()) {
            throw SmbError("NOT_FOUND", "Share name is required")
        }
        synchronized(poolLock) {
            val existing = pool[args.rootId]
            if (existing != null &&
                existing.key == args.poolKey &&
                existing.connection.isConnected &&
                existing.share.isConnected
            ) {
                return existing
            }
            existing?.closeQuietly()
            pool.remove(args.rootId)

            val connection = smbClient().connect(args.host, args.port)
            val session = try {
                connection.authenticate(buildAuth(args))
            } catch (e: Exception) {
                runCatching { connection.close() }
                throw e
            }
            val share = try {
                val connected = session.connectShare(args.shareName)
                connected as? DiskShare
                    ?: throw SmbError("NOT_FOUND", "Share ${args.shareName} is not a disk share")
            } catch (e: Exception) {
                runCatching { session.close() }
                runCatching { connection.close() }
                throw e
            }
            val created = PooledShare(args.poolKey, connection, session, share)
            if (!args.rootId.startsWith("_")) {
                pool[args.rootId] = created
            }
            return created
        }
    }

    private fun evictRoot(rootId: String) {
        synchronized(poolLock) {
            pool.remove(rootId)?.closeQuietly()
        }
    }

    private fun listDirectoryEntries(
        share: DiskShare,
        remotePath: String,
        recursive: Boolean,
    ): Map<String, Any> {
        val baseSmb = toSmbPath(remotePath)
        val out = ArrayList<Map<String, Any>>()
        data class DirNode(val smbDir: String, val relPrefix: String, val depth: Int)
        val queue = ArrayDeque<DirNode>()
        queue.add(DirNode(baseSmb, "", 0))
        var depthLimited = false

        while (queue.isNotEmpty()) {
            val node = queue.removeFirst()
            val items = share.list(node.smbDir)
            for (info in items) {
                val name = info.fileName
                if (name == "." || name == ".." || name.startsWith(".") || name == "__MACOSX") {
                    continue
                }
                val isDir = (info.fileAttributes and FileAttributes.FILE_ATTRIBUTE_DIRECTORY.value) != 0L
                val relPath = if (node.relPrefix.isEmpty()) name else "${node.relPrefix}/$name"
                out.add(
                    mapOf(
                        "relativePath" to relPath,
                        "name" to name,
                        "isDirectory" to isDir,
                        "sizeBytes" to if (isDir) 0L else info.endOfFile,
                        "lastModifiedMs" to info.lastWriteTime.toEpochMillis(),
                    ),
                )
                if (recursive && isDir) {
                    if (node.depth < MAX_DEPTH) {
                        val childSmb = if (node.smbDir.isEmpty()) name else "${node.smbDir}\\$name"
                        queue.add(DirNode(childSmb, relPath, node.depth + 1))
                    } else {
                        // 超出深度上限时必须显式标记截断，避免上层把深层目录误判为"已删除"而清理索引。
                        depthLimited = true
                    }
                }
            }
        }
        return mapOf(
            "entries" to out,
            "complete" to !depthLimited,
            "unreadableDirs" to 0,
            "depthLimited" to depthLimited,
        )
    }

    private fun readExactRange(
        file: com.hierynomus.smbj.share.File,
        offset: Long,
        length: Int,
    ): ByteArray {
        val buffer = ByteArray(length)
        var totalRead = 0
        while (totalRead < length) {
            val n = file.read(buffer, offset + totalRead, totalRead, length - totalRead)
            if (n <= 0) break
            totalRead += n
        }
        return if (totalRead == length) buffer else buffer.copyOf(totalRead)
    }

    private fun buildAuth(args: SmbArgs): AuthenticationContext =
        if (args.username.isEmpty() && args.password.isEmpty()) {
            AuthenticationContext.anonymous()
        } else {
            AuthenticationContext(
                args.username,
                args.password.toCharArray(),
                args.domain.ifEmpty { null },
            )
        }

    private fun parseArgs(call: MethodCall): SmbArgs = SmbArgs(
        rootId = call.argument<String>("rootId") ?: "_temp",
        host = (call.argument<String>("host") ?: "").trim(),
        port = (call.argument<Number>("port") ?: 445).toInt(),
        shareName = (call.argument<String>("shareName") ?: "").trim(),
        domain = (call.argument<String>("domain") ?: "").trim(),
        username = call.argument<String>("username") ?: "",
        password = call.argument<String>("password") ?: "",
    )

    private fun toSmbPath(raw: String): String =
        raw.replace('/', '\\').trim('\\')

    private fun mapSmbApiError(e: SMBApiException): SmbError {
        val code = when (e.status) {
            NtStatus.STATUS_LOGON_FAILURE,
            NtStatus.STATUS_ACCESS_DENIED,
            NtStatus.STATUS_ACCOUNT_DISABLED,
            NtStatus.STATUS_USER_SESSION_DELETED -> "AUTH_FAILED"
            NtStatus.STATUS_OBJECT_NAME_NOT_FOUND,
            NtStatus.STATUS_OBJECT_PATH_NOT_FOUND,
            NtStatus.STATUS_BAD_NETWORK_NAME -> "NOT_FOUND"
            else -> "IO_ERROR"
        }
        return SmbError(code, e.message ?: code)
    }

    private fun mapGenericError(e: Exception): SmbError =
        if (e is IOException) {
            SmbError("NETWORK_ERROR", e.message ?: "Network error")
        } else {
            SmbError("IO_ERROR", e.message ?: "SMB error")
        }

    private fun runAsync(result: MethodChannel.Result, task: () -> Any?) {
        ioExecutor.execute {
            try {
                val value = task()
                activity.runOnUiThread { result.success(value) }
            } catch (e: SmbError) {
                activity.runOnUiThread { result.error(e.code, e.message, null) }
            } catch (e: SMBApiException) {
                val mapped = mapSmbApiError(e)
                activity.runOnUiThread { result.error(mapped.code, mapped.message, null) }
            } catch (e: Exception) {
                val mapped = mapGenericError(e)
                activity.runOnUiThread { result.error(mapped.code, mapped.message, null) }
            }
        }
    }

    private class SmbError(val code: String, override val message: String) : Exception(message)

    companion object {
        const val CHANNEL = "yomu/smb"
        private const val MAX_DEPTH = 64
    }
}
