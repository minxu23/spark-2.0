package dev.sparkcloud.spark2

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.graphics.RectF
import android.media.ExifInterface
import android.os.Build
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.ResultPoint
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.multi.qrcode.detector.MultiDetector
import com.google.zxing.qrcode.decoder.Decoder
import dev.sparkcloud.spark2.core.PictureFitter
import dev.sparkcloud.spark2.core.PictureFitter.Answer
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Makes the pictures of a page small enough to keep. The numbers are those of `PagePictures.swift`. */
object Pictures : PictureFitter {
    /** A file up to this size stays as it came. */
    private const val PLAIN = 600_000
    private const val MOVING = 3_000_000
    private const val SHOWN = 2400
    private const val LONGEST = 30_000

    override fun largeQrCodes(data: ByteArray): List<String> {
        val image = shown(data, readPixels = true) ?: return emptyList()
        val width = image.width
        val height = image.height
        val pixels = IntArray(width * height)
        image.getPixels(pixels, 0, width, 0, 0, width, height)
        image.recycle()
        val bitmap = BinaryBitmap(HybridBinarizer(RGBLuminanceSource(width, height, pixels)))
        val codes = try {
            MultiDetector(bitmap.blackMatrix).detectMulti(mapOf(DecodeHintType.TRY_HARDER to true))
        } catch (_: ReaderException) { return emptyList() }
        val decoder = Decoder()
        return codes.mapNotNull { code ->
            // Finder centres are 3.5 modules in from each edge. Exclude the quiet zone.
            val (bottom, corner, right) = code.points
            val modules = code.bits.width
            val scale = modules.toDouble() / (modules - 7)
            val area = ResultPoint.distance(bottom, corner) * ResultPoint.distance(corner, right) * scale * scale
            if (area * 20 < width * height) null else try {
                decoder.decode(code.bits).text
            } catch (_: ReaderException) { null }
        }
    }

    override suspend fun fit(data: ByteArray): Answer = withContext(Dispatchers.Default) {
        val facts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(data, 0, data.size, facts)
        val width = facts.outWidth
        val height = facts.outHeight
        val ending = mapOf("image/jpeg" to "jpg", "image/png" to "png", "image/gif" to "gif", "image/webp" to "webp")[facts.outMimeType]
        when {
            width <= 0 || height <= 0 -> Answer.Missing
            width < 40 || height < 40 -> Answer.Tiny
            // A small file can claim to be huge.
            width > LONGEST || height > LONGEST || width.toLong() * height > 40_000_000 -> Answer.Missing
            // Only the first picture of a moving one could be made smaller.
            ending != null && data.size <= (if (ending == "gif") MOVING else PLAIN) -> Answer.Picture(data, ending, width to height)
            else -> smaller(data, width, height)?.let { Answer.Picture(it, "jpg", width to height) } ?: Answer.Missing
        }
    }

    private fun smaller(data: ByteArray, width: Int, height: Int): ByteArray? = try {
        // A long picture keeps its width, or its words could not be read.
        val scale = min(1.0, min(1600.0 / min(width, height), sqrt(10_000_000.0 / (width.toDouble() * height))))
        val options = BitmapFactory.Options().apply { inSampleSize = generateSequence(1) { it * 2 }.takeWhile { it * scale <= 1.0 }.last() }
        BitmapFactory.decodeByteArray(data, 0, data.size, options)?.let { upright(it, data) }?.let { source ->
            val turned = (source.width > source.height) != (width > height) && source.width != source.height
            val page = Bitmap.createBitmap(max(1, ((if (turned) height else width) * scale).toInt()), max(1, ((if (turned) width else height) * scale).toInt()), Bitmap.Config.ARGB_8888)
            Canvas(page).run {
                // JPEG knows no clear places, which would turn black.
                drawColor(Color.WHITE)
                drawBitmap(source, null, RectF(0f, 0f, page.width.toFloat(), page.height.toFloat()), android.graphics.Paint(android.graphics.Paint.FILTER_BITMAP_FLAG))
            }
            source.recycle()
            ByteArrayOutputStream().also { page.compress(Bitmap.CompressFormat.JPEG, 80, it); page.recycle() }.toByteArray()
        }
    } catch (_: OutOfMemoryError) { null }

    /** Width and height as it will stand on the screen, without opening the picture. */
    fun size(data: ByteArray): Pair<Int, Int>? {
        val facts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(data, 0, data.size, facts)
        // No screen has room for a line of a million points.
        if (facts.outWidth !in 1..LONGEST || facts.outHeight !in 1..LONGEST) return null
        return if (held(data) in 5..8) facts.outHeight to facts.outWidth else facts.outWidth to facts.outHeight
    }

    private fun held(data: ByteArray) = try { ExifInterface(ByteArrayInputStream(data)).getAttributeInt(ExifInterface.TAG_ORIENTATION, 0) } catch (_: IOException) { 0 }

    /** A camera writes how it was held beside the picture, and a new file would lose that. */
    private fun upright(source: Bitmap, data: ByteArray): Bitmap {
        val turn = Matrix().apply {
            when (held(data)) {
                ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> postScale(-1f, 1f)
                ExifInterface.ORIENTATION_ROTATE_180 -> postRotate(180f)
                ExifInterface.ORIENTATION_FLIP_VERTICAL -> postScale(1f, -1f)
                ExifInterface.ORIENTATION_TRANSPOSE -> { postRotate(90f); postScale(-1f, 1f) }
                ExifInterface.ORIENTATION_ROTATE_90 -> postRotate(90f)
                ExifInterface.ORIENTATION_TRANSVERSE -> { postRotate(270f); postScale(-1f, 1f) }
                ExifInterface.ORIENTATION_ROTATE_270 -> postRotate(270f)
            }
        }
        if (turn.isIdentity) return source
        return Bitmap.createBitmap(source, 0, 0, source.width, source.height, turn, true).also { if (it !== source) source.recycle() }
    }

    /** For the screen. A small file can claim to be huge, so decode no more than a screen needs. */
    fun shown(data: ByteArray, readPixels: Boolean = false): Bitmap? = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(data))) { decoder, info, _ ->
                if (readPixels) decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                val scale = shrink(info.size.width, info.size.height)
                if (scale < 1) decoder.setTargetSize(max(1, (info.size.width * scale).toInt()), max(1, (info.size.height * scale).toInt()))
            }
        } else {
            val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(data, 0, data.size, options)
            val scale = shrink(options.outWidth, options.outHeight)
            options.inSampleSize = generateSequence(1) { it * 2 }.first { it * scale >= 1 }
            options.inJustDecodeBounds = false
            BitmapFactory.decodeByteArray(data, 0, data.size, options)?.let { upright(it, data) }
        }
    } catch (_: IOException) { null } catch (_: OutOfMemoryError) { null }

    /** A long picture keeps more of its width, or its words could not be read. */
    private fun shrink(width: Int, height: Int): Double =
        if (width <= 0 || height <= 0) 1.0 else min(1.0, min(SHOWN.toDouble() / min(width, height), sqrt(9_000_000.0 / (width.toDouble() * height))))
}
