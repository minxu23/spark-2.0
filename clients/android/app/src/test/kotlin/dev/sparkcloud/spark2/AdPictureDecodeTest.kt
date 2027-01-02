package dev.sparkcloud.spark2

import android.graphics.Bitmap
import android.graphics.Color
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import dev.sparkcloud.spark2.core.PictureFitter
import java.io.ByteArrayOutputStream
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(AndroidJUnit4::class)
@Config(application = TrialApp::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AdPictureDecodeTest {
    @Test fun readsOriginalDimensionsAndOnlyCodesCoveringEnoughOfTheImage() = runBlocking {
        val words = "https://example.org/sample"
        val code = QRCodeWriter().encode(words, BarcodeFormat.QR_CODE, 240, 240)
        fun png(width: Int, height: Int): ByteArray {
            val image = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            image.eraseColor(Color.WHITE)
            val pixels = IntArray(240 * 240) { if (code[it % 240, it / 240]) Color.BLACK else Color.WHITE }
            image.setPixels(pixels, 0, 240, (width - 240) / 2, (height - 240) / 2, 240, 240)
            return ByteArrayOutputStream().also { image.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
        }
        val banner = png(300, 250)
        assertEquals(300 to 250, (Pictures.fit(banner) as PictureFitter.Answer.Picture).originalSize)
        assertEquals(listOf(words), Pictures.largeQrCodes(banner))
        assertTrue(Pictures.largeQrCodes(png(1200, 1200)).isEmpty())
    }
}
