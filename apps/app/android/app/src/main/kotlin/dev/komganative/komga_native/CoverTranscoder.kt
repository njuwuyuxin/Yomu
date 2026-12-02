package dev.komganative.komga_native

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import java.io.ByteArrayOutputStream
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Android 原生封面缩略图降采样与 WebP/JPEG 有损转码器。
 *
 * 相比 Flutter `ui.ImageByteFormat.png` 无损编码，同等宽度（360px）的漫画封面体积
 * 可由 250~450 KB 降至 18~35 KB，显著减轻小存储墨水屏设备的机内存储压力。
 */
object CoverTranscoder {
    private const val WIDE_WRAPAROUND_ASPECT = 1.35
    private const val WRAPAROUND_FRONT_RATIO = 0.48

    data class Result(val bytes: ByteArray, val format: String)

    fun transcode(
        rawBytes: ByteArray,
        targetWidth: Int,
        quality: Int,
        cropWideWraparound: Boolean,
        cropRightHalf: Boolean,
    ): Result? {
        if (rawBytes.isEmpty() || targetWidth <= 0) return null
        val safeQuality = quality.coerceIn(1, 100)

        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, bounds)
        val rawW = bounds.outWidth
        val rawH = bounds.outHeight
        if (rawW <= 0 || rawH <= 0) return null

        val isWideWraparound =
            cropWideWraparound && (rawW.toDouble() / rawH.toDouble()) > WIDE_WRAPAROUND_ASPECT
        val decodeTargetW = if (isWideWraparound) {
            (targetWidth * 2).coerceAtMost(rawW)
        } else {
            targetWidth.coerceAtMost(rawW)
        }.coerceAtLeast(1)

        var sampleSize = 1
        while ((rawW / (sampleSize * 2)) >= decodeTargetW) {
            sampleSize *= 2
        }

        val decodeOpts = BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, decodeOpts)
            ?: return null

        var working: Bitmap = decoded
        var cropped: Bitmap? = null
        var scaled: Bitmap? = null
        try {
            if (isWideWraparound && working.width > 2 && working.height > 0) {
                val cropW = (working.width * WRAPAROUND_FRONT_RATIO)
                    .roundToInt()
                    .coerceIn(1, working.width)
                val left = if (cropRightHalf) (working.width - cropW).coerceAtLeast(0) else 0
                cropped = Bitmap.createBitmap(working, left, 0, cropW, working.height)
                working = cropped
            }

            if (working.width > targetWidth && working.width > 0 && working.height > 0) {
                val outH = max(
                    1,
                    (working.height.toDouble() * targetWidth.toDouble() / working.width.toDouble())
                        .roundToInt(),
                )
                scaled = Bitmap.createScaledBitmap(working, targetWidth, outH, true)
                working = scaled
            }

            return compressToLossy(working, safeQuality)
        } finally {
            if (scaled != null && scaled !== cropped && scaled !== decoded) {
                scaled.recycle()
            }
            if (cropped != null && cropped !== decoded) {
                cropped.recycle()
            }
            decoded.recycle()
        }
    }

    private fun compressToLossy(bitmap: Bitmap, quality: Int): Result? {
        val webpOut = ByteArrayOutputStream()
        val webpFormat = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Bitmap.CompressFormat.WEBP_LOSSY
        } else {
            @Suppress("DEPRECATION")
            Bitmap.CompressFormat.WEBP
        }
        if (bitmap.compress(webpFormat, quality, webpOut) && webpOut.size() > 0) {
            return Result(bytes = webpOut.toByteArray(), format = "webp")
        }

        val jpegOut = ByteArrayOutputStream()
        if (bitmap.compress(Bitmap.CompressFormat.JPEG, quality, jpegOut) && jpegOut.size() > 0) {
            return Result(bytes = jpegOut.toByteArray(), format = "jpeg")
        }
        return null
    }
}
