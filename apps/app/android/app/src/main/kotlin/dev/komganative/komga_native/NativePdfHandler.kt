package dev.komganative.komga_native

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.pdf.LoadParams
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.Build
import android.os.ParcelFileDescriptor
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileNotFoundException
import java.util.LinkedHashMap
import java.util.concurrent.ExecutorService
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Android 原生 `PdfRenderer` 按需光栅化与句柄缓存处理器（LMB-11）。
 *
 * 零第三方依赖；支持标准清晰度与缩放高清重绘（上限 3200px），
 * Android 15 (API 35)+ 原生支持密码解锁加密 PDF，低版本遇到加密文档准确返回 `INVALID_PASSWORD`。
 */
class NativePdfHandler(
    private val activity: Activity,
    private val ioExecutor: ExecutorService,
) {
    /** 打开文件本身失败（路径没了 / 授权被回收），与"PDF 需要密码"必须区分开。 */
    private class PdfAccessException(val code: String, message: String) : Exception(message)

    private class OpenPdf(
        val pfd: ParcelFileDescriptor,
        val renderer: PdfRenderer,
        val password: String?,
    )

    private val lock = Any()
    private val openDocs = object : LinkedHashMap<String, OpenPdf>(4, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, OpenPdf>?): Boolean {
            if (size > MAX_OPEN_DOCS && eldest != null) {
                closeQuietly(eldest.value)
                return true
            }
            return false
        }
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "inspect" -> {
                val path = call.argument<String>("filePath")
                val password = call.argument<String>("password")
                if (path.isNullOrEmpty()) {
                    result.error("IO_ERROR", "Missing filePath", null)
                    return
                }
                ioExecutor.execute {
                    try {
                        val info = inspectDocument(path, password)
                        activity.runOnUiThread { result.success(info) }
                    } catch (e: PdfAccessException) {
                        activity.runOnUiThread { result.error(e.code, e.message, null) }
                    } catch (e: SecurityException) {
                        // PdfRenderer 只在文档确实受密码保护时才抛 SecurityException；
                        // 文件/授权问题已在 acquire() 里转成 PdfAccessException。
                        activity.runOnUiThread {
                            if (Build.VERSION.SDK_INT < 35) {
                                result.error(
                                    "PDF_PASSWORD_UNSUPPORTED",
                                    "Encrypted PDF unlocking requires Android 15 or newer",
                                    null,
                                )
                            } else {
                                result.error("INVALID_PASSWORD", e.message ?: "Password required", null)
                            }
                        }
                    } catch (e: Exception) {
                        activity.runOnUiThread {
                            result.error("CORRUPTED", e.message ?: "Failed to inspect PDF", null)
                        }
                    }
                }
            }
            "renderPage" -> {
                val path = call.argument<String>("filePath")
                val pageNumber = call.argument<Int>("pageNumber") ?: 1
                val targetWidth = (call.argument<Int>("targetWidthPx") ?: 1600).coerceIn(240, 3200)
                val clipTop = (call.argument<Number>("clipTopFraction"))?.toDouble()
                val clipBottom = (call.argument<Number>("clipBottomFraction"))?.toDouble()
                val password = call.argument<String>("password")
                if (path.isNullOrEmpty()) {
                    result.error("IO_ERROR", "Missing filePath", null)
                    return
                }
                ioExecutor.execute {
                    try {
                        val pngBytes = renderPageBytes(
                            path,
                            pageNumber,
                            targetWidth,
                            clipTop,
                            clipBottom,
                            password,
                        )
                        activity.runOnUiThread { result.success(pngBytes) }
                    } catch (e: PdfAccessException) {
                        activity.runOnUiThread { result.error(e.code, e.message, null) }
                    } catch (e: SecurityException) {
                        activity.runOnUiThread {
                            if (Build.VERSION.SDK_INT < 35) {
                                result.error(
                                    "PDF_PASSWORD_UNSUPPORTED",
                                    "Encrypted PDF unlocking requires Android 15 or newer",
                                    null,
                                )
                            } else {
                                result.error("INVALID_PASSWORD", e.message ?: "Password required", null)
                            }
                        }
                    } catch (e: Exception) {
                        activity.runOnUiThread {
                            result.error("IO_ERROR", e.message ?: "Failed to render PDF page", null)
                        }
                    }
                }
            }
            "closeDocument" -> {
                val path = call.argument<String>("filePath")
                ioExecutor.execute {
                    if (!path.isNullOrEmpty()) {
                        synchronized(lock) {
                            openDocs.remove(path)?.let { closeQuietly(it) }
                        }
                    }
                    activity.runOnUiThread { result.success(null) }
                }
            }
            else -> result.notImplemented()
        }
    }

    fun closeAll() {
        synchronized(lock) {
            for (doc in openDocs.values) {
                closeQuietly(doc)
            }
            openDocs.clear()
        }
    }

    private fun acquire(path: String, password: String?): OpenPdf {
        val existing = openDocs[path]
        if (existing != null && existing.password == password) {
            return existing
        }
        if (existing != null) {
            openDocs.remove(path)
            closeQuietly(existing)
        }
        // 打开文件失败 = 路径没了 / SAF 授权被回收，绝不能落到"需要密码"分支。
        val pfd = try {
            if (path.startsWith("content://")) {
                activity.applicationContext.contentResolver.openFileDescriptor(Uri.parse(path), "r")
                    ?: throw PdfAccessException("PERMISSION_DENIED", "Unable to open SAF PDF URI: $path")
            } else {
                val file = File(path)
                if (!file.exists()) {
                    throw PdfAccessException("IO_ERROR", "PDF file does not exist: $path")
                }
                ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
            }
        } catch (e: SecurityException) {
            throw PdfAccessException("PERMISSION_DENIED", e.message ?: "PDF access denied: $path")
        } catch (e: FileNotFoundException) {
            throw PdfAccessException("IO_ERROR", e.message ?: "PDF file is missing: $path")
        }
        val renderer = try {
            if (Build.VERSION.SDK_INT >= 35 && !password.isNullOrEmpty()) {
                val params = LoadParams.Builder().setPassword(password).build()
                PdfRenderer(pfd, params)
            } else {
                PdfRenderer(pfd)
            }
        } catch (e: Exception) {
            try {
                pfd.close()
            } catch (_: Exception) {
            }
            throw e
        }
        val opened = OpenPdf(pfd, renderer, password)
        openDocs[path] = opened
        return opened
    }

    private fun inspectDocument(path: String, password: String?): Map<String, Any> {
        synchronized(lock) {
            val doc = acquire(path, password)
            val count = doc.renderer.pageCount
            val pages = ArrayList<Map<String, Any>>(count)
            for (i in 0 until count) {
                doc.renderer.openPage(i).use { page ->
                    val w = page.width
                    val h = page.height
                    val gutters = if (w > 0 && h > 0 && h.toDouble() / w.toDouble() > TALL_SPLIT_ASPECT) {
                        detectGutterBands(page, w, h)
                    } else {
                        emptyList()
                    }
                    pages.add(
                        mapOf(
                            "pageNumber" to (i + 1),
                            "width" to w,
                            "height" to h,
                            "gutterBands" to gutters,
                        ),
                    )
                }
            }
            return mapOf(
                "pageCount" to count,
                "pages" to pages,
                "outline" to emptyList<Map<String, Any>>(),
            )
        }
    }

    /**
     * 对超长条漫 PDF 页用等比低清探针位图（≤ 144 × 4096）扫描水平纯色留白带，
     * 返回 PDF 点坐标下的平坦闭开区间 `[startPt0, endPt0, ...]`，供上层智能分页落刀。
     */
    private fun detectGutterBands(page: PdfRenderer.Page, pageW: Int, pageH: Int): List<Int> {
        val scale = min(GUTTER_PROBE_MAX_WIDTH.toDouble() / pageW, GUTTER_PROBE_MAX_HEIGHT.toDouble() / pageH)
        val probeW = (pageW * scale).roundToInt().coerceIn(32, GUTTER_PROBE_MAX_WIDTH)
        val probeH = (pageH * scale).roundToInt().coerceIn(64, GUTTER_PROBE_MAX_HEIGHT)
        val bitmap = try {
            Bitmap.createBitmap(probeW, probeH, Bitmap.Config.ARGB_8888)
        } catch (_: OutOfMemoryError) {
            return emptyList()
        }
        try {
            val canvas = Canvas(bitmap)
            canvas.drawColor(Color.WHITE)
            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)

            val row = IntArray(probeW)
            val margin = (probeW * 0.03).toInt().coerceIn(0, probeW / 6)
            val xStart = margin
            val xEnd = (probeW - margin).coerceAtLeast(xStart + 1)
            val bands = ArrayList<Int>(64)
            var runStart = -1

            for (y in 0 until probeH) {
                bitmap.getPixels(row, 0, probeW, 0, y, probeW, 1)
                var minR = 255
                var maxR = 0
                var minG = 255
                var maxG = 0
                var minB = 255
                var maxB = 0
                for (x in xStart until xEnd) {
                    val px = row[x]
                    val r = (px shr 16) and 0xFF
                    val g = (px shr 8) and 0xFF
                    val b = px and 0xFF
                    if (r < minR) minR = r
                    if (r > maxR) maxR = r
                    if (g < minG) minG = g
                    if (g > maxG) maxG = g
                    if (b < minB) minB = b
                    if (b > maxB) maxB = b
                }
                val uniform = (maxR - minR) <= GUTTER_CHANNEL_TOLERANCE &&
                    (maxG - minG) <= GUTTER_CHANNEL_TOLERANCE &&
                    (maxB - minB) <= GUTTER_CHANNEL_TOLERANCE
                if (uniform) {
                    if (runStart < 0) runStart = y
                } else if (runStart >= 0) {
                    if (y - runStart >= GUTTER_MIN_PROBE_ROWS) {
                        val sPt = (runStart.toLong() * pageH / probeH).toInt()
                        val ePt = (y.toLong() * pageH / probeH).toInt()
                        if (ePt > sPt) {
                            bands.add(sPt)
                            bands.add(ePt)
                        }
                    }
                    runStart = -1
                }
            }
            if (runStart >= 0 && probeH - runStart >= GUTTER_MIN_PROBE_ROWS) {
                val sPt = (runStart.toLong() * pageH / probeH).toInt()
                if (pageH > sPt) {
                    bands.add(sPt)
                    bands.add(pageH)
                }
            }
            return bands
        } finally {
            bitmap.recycle()
        }
    }

    private fun renderPageBytes(
        path: String,
        pageNumber: Int,
        targetWidthPx: Int,
        clipTopFraction: Double?,
        clipBottomFraction: Double?,
        password: String?,
    ): ByteArray {
        synchronized(lock) {
            val doc = acquire(path, password)
            val index = (pageNumber - 1).coerceIn(0, (doc.renderer.pageCount - 1).coerceAtLeast(0))
            doc.renderer.openPage(index).use { page ->
                val pageW = page.width.coerceAtLeast(1)
                val pageH = page.height.coerceAtLeast(1)
                val topFrac = (clipTopFraction ?: 0.0).coerceIn(0.0, 1.0)
                val bottomFrac = (clipBottomFraction ?: 1.0).coerceIn(topFrac, 1.0)
                val isCropped = topFrac > 0.0001 || bottomFrac < 0.9999
                val regionTopPt = topFrac * pageH
                val regionHeightPt = ((bottomFrac - topFrac) * pageH).coerceAtLeast(1.0)

                // 严格等比缩放，避免超长页触发高度上限时被纵向压扁。
                val desiredScale = targetWidthPx.toDouble() / pageW.toDouble()
                val maxScaleForHeight = MAX_RENDER_HEIGHT_PX.toDouble() / regionHeightPt
                val scale = min(desiredScale, maxScaleForHeight)
                val renderW = (pageW * scale).roundToInt().coerceIn(1, 3200)
                val renderH = (regionHeightPt * scale).roundToInt().coerceIn(1, MAX_RENDER_HEIGHT_PX)
                val bitmap = Bitmap.createBitmap(renderW, renderH, Bitmap.Config.ARGB_8888)
                try {
                    val canvas = Canvas(bitmap)
                    canvas.drawColor(Color.WHITE)
                    val matrix = Matrix().apply {
                        setScale(scale.toFloat(), scale.toFloat())
                        if (isCropped) {
                            postTranslate(0f, -(regionTopPt * scale).toFloat())
                        }
                    }
                    page.render(bitmap, null, matrix, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    val out = ByteArrayOutputStream()
                    bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                    return out.toByteArray()
                } finally {
                    bitmap.recycle()
                }
            }
        }
    }

    private fun closeQuietly(doc: OpenPdf) {
        try {
            doc.renderer.close()
        } catch (_: Exception) {
        }
        try {
            doc.pfd.close()
        } catch (_: Exception) {
        }
    }

    companion object {
        const val CHANNEL = "yomu/native_pdf"
        private const val MAX_OPEN_DOCS = 2
        private const val MAX_RENDER_HEIGHT_PX = 6400
        private const val TALL_SPLIT_ASPECT = 3.0
        private const val GUTTER_PROBE_MAX_WIDTH = 144
        private const val GUTTER_PROBE_MAX_HEIGHT = 4096
        private const val GUTTER_CHANNEL_TOLERANCE = 20
        private const val GUTTER_MIN_PROBE_ROWS = 2
    }
}
