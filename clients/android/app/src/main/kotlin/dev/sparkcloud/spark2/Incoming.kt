package dev.sparkcloud.spark2

import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.core.content.IntentCompat
import dev.sparkcloud.spark2.core.LinkText
import dev.sparkcloud.spark2.core.LocalLibrary
import dev.sparkcloud.spark2.core.NamedFile
import dev.sparkcloud.spark2.core.NoteDraft
import dev.sparkcloud.spark2.core.SparkText
import dev.sparkcloud.spark2.core.WebAddress
import dev.sparkcloud.spark2.core.firstPoints
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** What another app hands over, or what the person chose from the files of the phone. */
class Incoming(
    val title: String, val address: String? = null, val text: String = "", val remark: String = "", val files: List<NamedFile> = emptyList(),
    val isGuess: Boolean = false, val missed: Int = 0, val tooLarge: Int = 0, val tooMany: Int = 0, val selection: Boolean = false, val blocked: Boolean = false,
) {
    val linkOnly get() = address != null && text.isEmpty() && files.isEmpty() && !selection
    /** A PDF alone. */
    val isPaper get() = address == null && text.isEmpty() && files.singleOrNull()?.name?.endsWith(".pdf", ignoreCase = true) == true
    val isEmpty get() = address == null && files.isEmpty() && !SparkText.hasVisibleText(text)

    companion object {
        suspend fun from(intent: Intent, context: Context): Incoming {
            val files = when (intent.action) {
                Intent.ACTION_SEND -> listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
                Intent.ACTION_SEND_MULTIPLE -> IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
                else -> emptyList()
            }
            if (intent.action == Intent.ACTION_PROCESS_TEXT) {
                val selected = intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString().orEmpty().trim()
                if (!SparkText.hasVisibleText(selected)) return Incoming("")
                if (LinkText.containsPrivateLink(selected)) return Incoming("", blocked = true)
                val source = intent.getStringExtra(Intent.EXTRA_REFERRER_NAME)?.takeIf(WebAddress::shareable)
                return Incoming(NoteDraft.title(selected), source, selected, selection = true)
            }
            val words = (intent.getCharSequenceExtra(Intent.EXTRA_TEXT) ?: intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT))?.toString().orEmpty().trim()
            return of(words, intent.getStringExtra(Intent.EXTRA_SUBJECT) ?: intent.getStringExtra(Intent.EXTRA_TITLE) ?: "", files, context)
        }

        suspend fun of(words: String, subject: String, uris: List<Uri>, context: Context): Incoming {
            if (LinkText.containsPrivateLink(words) || LinkText.containsPrivateLink(subject)) return Incoming("", blocked = true)
            val files = mutableListOf<NamedFile>()
            val texts = mutableListOf<String>()
            var name: String? = null
            var missed = 0
            var tooLarge = 0
            var room = LocalLibrary.MOST_BYTES
            for (uri in uris.take(LocalLibrary.MOST_FILES)) {
                // Another app may name a file of Spark itself, which it could not read. The number of a user may stand before the name.
                val file = if (uri.scheme != ContentResolver.SCHEME_CONTENT || uri.authority?.substringAfterLast('@')?.startsWith(context.packageName) == true) null else read(uri, room, context)
                val written = file?.takeIf { it.data.size <= room && isText(it.name) }?.let { decoded(it.data) }
                when {
                    file == null -> missed += 1
                    file.data.size > room -> tooLarge += 1
                    // Written text becomes an article and not an attachment.
                    written != null -> {
                        texts += written
                        name = name ?: file.name.substringBeforeLast('.')
                        room -= file.data.size
                    }
                    else -> { files += file; room -= file.data.size }
                }
            }
            val lines = words.trim().lines()
            val edge = listOf(lines.last(), lines.first()).firstOrNull { line ->
                line.trim().startsWith("http", true) && LinkText.only(line.trim())?.rest == ""
            }
            val prose = if (edge == null) "" else words.removeSuffix(edge).removePrefix(edge).trim()
            val article = prose.length > 200 && prose.lines().count { it.trim().length >= 30 } >= 2 &&
                !Regex("登录后|付费阅读|阅读全文|点击查看|内容摘要|sign in|log in", RegexOption.IGNORE_CASE).containsMatchIn(prose)
            val link = if (article) LinkText.only(edge.orEmpty()) else LinkText.only(words)
            if (link != null && !WebAddress.shareable(link.address)) return Incoming("", blocked = true)
            if (article) texts.add(0, prose)
            var title = subject.trim()
            var remark = ""
            var isGuess = false
            if (article) {
                if (title.isBlank() || title == words) title = NoteDraft.title(prose)
            } else if (link != null) {
                // Many apps share a title, the address and an invitation as one text.
                if (title.isEmpty() || title == words) {
                    title = link.rest.firstPoints(120)
                    isGuess = title.isNotEmpty()
                }
                if (link.rest.isNotEmpty() && link.rest != title) remark = link.rest
            } else if (words.isNotEmpty() && words != title) texts.add(0, words)
            if (title.length > 120) {
                // Some apps put the whole text where the title belongs.
                if (texts.isEmpty() && link == null) texts += title
                title = NoteDraft.title(title)
            }
            // Some apps send the same words as the title and as the text.
            if (texts.isEmpty() && link == null && files.isEmpty() && words.isNotEmpty()) texts += words
            val text = texts.joinToString("\n\n")
            if (title.isEmpty()) title = name ?: NoteDraft.title(text).ifEmpty { files.firstOrNull()?.name ?: link?.address?.let(WebAddress::linkTitle) ?: "未命名" }
            return Incoming(title, link?.address, text, remark, files, isGuess, missed, tooLarge, maxOf(0, uris.size - LocalLibrary.MOST_FILES))
        }

        private fun isText(name: String) = name.substringAfterLast('.', "").lowercase() in listOf("txt", "md", "markdown")

        private fun decoded(data: ByteArray): String? = try {
            Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(data)).toString().removePrefix("\uFEFF")
        } catch (_: java.nio.charset.CharacterCodingException) { null }

        /** Reads one byte more than there is room for, which tells that it is too large. */
        private suspend fun read(uri: Uri, room: Int, context: Context): NamedFile? = withContext(Dispatchers.IO) {
            try {
                val resolver = context.contentResolver
                var name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
                    ?: uri.lastPathSegment ?: "文件"
                if ('.' !in name) MimeTypeMap.getSingleton().getExtensionFromMimeType(resolver.getType(uri))?.let { name += ".$it" }
                resolver.openInputStream(uri)?.use { input ->
                    val data = java.io.ByteArrayOutputStream()
                    val part = ByteArray(65_536)
                    while (data.size() <= room) {
                        val count = input.read(part)
                        if (count < 0) break
                        data.write(part, 0, count)
                    }
                    NamedFile(name, data.toByteArray())
                }
            } catch (_: IOException) { null } catch (_: RuntimeException) {
                // The other app took the file back, or never had the right to lend it.
                null
            }
        }
    }
}
