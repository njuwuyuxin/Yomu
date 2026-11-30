package dev.komganative.komga_native

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.security.MessageDigest
import java.util.concurrent.ExecutorService

/**
 * 应用内自更新原生能力桥接（通道名 `yomu/app_updater`）。
 *
 * - Google Play 构建（`BuildConfig.ENABLE_SELF_UPDATE == false`）下 `canInstallApk` 返回 false，
 *   `installApk` 直接拒绝，且清单中不含 `REQUEST_INSTALL_PACKAGES`。
 * - 仅允许安装位于 `cacheDir/updates/` 内的已校验 APK 文件，最小化 FileProvider 暴露面。
 */
class AppUpdaterHandler(
    private val activity: Activity,
    private val ioExecutor: ExecutorService,
) {
    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "canInstallApk" -> result.success(BuildConfig.ENABLE_SELF_UPDATE)
            "getSupportedAbis" -> result.success(Build.SUPPORTED_ABIS.toList())
            "computeFileSha256" -> handleComputeSha256(call, result)
            "installApk" -> handleInstallApk(call, result)
            "openExternalUrl" -> handleOpenExternalUrl(call, result)
            else -> result.notImplemented()
        }
    }

    private fun handleComputeSha256(call: MethodCall, result: MethodChannel.Result) {
        val rawPath = call.argument<String>("path")?.trim()
        if (rawPath.isNullOrEmpty()) {
            result.error("INVALID_PATH", "File path is empty", null)
            return
        }
        ioExecutor.execute {
            try {
                val file = File(rawPath)
                if (!file.isFile) {
                    activity.runOnUiThread {
                        result.error("FILE_NOT_FOUND", "File does not exist", null)
                    }
                    return@execute
                }
                val digest = MessageDigest.getInstance("SHA-256")
                val buffer = ByteArray(64 * 1024)
                FileInputStream(file).use { input ->
                    while (true) {
                        val read = input.read(buffer)
                        if (read <= 0) break
                        digest.update(buffer, 0, read)
                    }
                }
                val hex = digest.digest().joinToString("") { byte ->
                    "%02x".format(byte)
                }
                activity.runOnUiThread { result.success(hex) }
            } catch (error: Exception) {
                activity.runOnUiThread {
                    result.error("IO_ERROR", error.message ?: "Failed to hash file", null)
                }
            }
        }
    }

    private fun handleInstallApk(call: MethodCall, result: MethodChannel.Result) {
        if (!BuildConfig.ENABLE_SELF_UPDATE) {
            result.error("UNSUPPORTED", "Self-update is disabled for this build", null)
            return
        }
        val rawPath = call.argument<String>("path")?.trim()
        if (rawPath.isNullOrEmpty()) {
            result.error("INVALID_PATH", "APK path is empty", null)
            return
        }
        try {
            val updatesRoot = File(activity.applicationContext.cacheDir, "updates").canonicalFile
            val targetFile = File(rawPath).canonicalFile
            val rootPrefix = updatesRoot.path + File.separator
            if (!targetFile.path.startsWith(rootPrefix)) {
                result.error("INVALID_PATH", "APK must reside inside cache/updates", null)
                return
            }
            if (!targetFile.isFile) {
                result.error("FILE_NOT_FOUND", "APK file not found", null)
                return
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                !activity.packageManager.canRequestPackageInstalls()
            ) {
                val settingsIntent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:${activity.packageName}"),
                ).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                activity.startActivity(settingsIntent)
                result.success("permission_required")
                return
            }

            val authority = "${activity.packageName}.update_file_provider"
            val contentUri = FileProvider.getUriForFile(
                activity.applicationContext,
                authority,
                targetFile,
            )
            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(contentUri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(installIntent)
            result.success("launched")
        } catch (error: Exception) {
            result.error("IO_ERROR", error.message ?: "Failed to launch APK installer", null)
        }
    }

    private fun handleOpenExternalUrl(call: MethodCall, result: MethodChannel.Result) {
        val rawUrl = call.argument<String>("url")?.trim()
        if (rawUrl.isNullOrEmpty()) {
            result.success(false)
            return
        }
        val uri = runCatching { Uri.parse(rawUrl) }.getOrNull()
        val scheme = uri?.scheme?.lowercase()
        if (uri == null || (scheme != "https" && scheme != "http")) {
            result.success(false)
            return
        }
        try {
            val intent = Intent(Intent.ACTION_VIEW, uri).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(intent)
            result.success(true)
        } catch (_: Exception) {
            result.success(false)
        }
    }

    companion object {
        const val CHANNEL = "yomu/app_updater"
    }
}
