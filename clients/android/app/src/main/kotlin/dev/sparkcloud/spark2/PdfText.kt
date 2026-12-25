package dev.sparkcloud.spark2

import android.content.Context
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.io.MemoryUsageSetting
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.text.PDFTextStripper
import dev.sparkcloud.spark2.core.PdfPages
import java.io.IOException

/** The words of a PDF. Android shows its pages but tells their words only since version 15, so PDFBox reads them. */
class PdfText private constructor(private val file: PDDocument) : PdfPages {
    private val reader = PDFTextStripper().apply { lineSeparator = "\n" }
    override val count get() = file.numberOfPages
    override val title get() = file.documentInformation?.title.orEmpty()

    override fun words(page: Int): String {
        reader.startPage = page + 1
        reader.endPage = page + 1
        return reader.getText(file)
    }

    override fun close() = file.close()

    companion object {
        /** So much of an open file stays in memory. The rest lies in the cache for as long as it is open. */
        private const val HELD = 24L * 1024 * 1024

        /** Null when it is damaged or locked. */
        fun open(context: Context, data: ByteArray): PdfText? {
            PDFBoxResourceLoader.init(context.applicationContext)
            return try { PdfText(PDDocument.load(data, "", null, null, MemoryUsageSetting.setupMixed(HELD).setTempDir(context.cacheDir))) } catch (_: IOException) { null }
        }
    }
}
