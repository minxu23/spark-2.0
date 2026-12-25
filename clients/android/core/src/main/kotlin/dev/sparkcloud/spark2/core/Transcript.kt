package dev.sparkcloud.spark2.core

import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull

/** What was said in an episode, with the second at which each part begins. The rules and the file are those of `Transcript.swift`. */
@Serializable
data class Transcript(
    val parts: List<Part>,
    /** Such as "en" or "zh-Hans". */
    val language: String,
    val origin: Origin,
    /** What the page says about the episode, which often names the guests. */
    val about: String = "",
    /** Of the video, when the subscription did not know them. */
    val title: String = "",
    val seconds: Int = 0,
    val show: String = "",
) {
    @Serializable
    data class Part(val at: Double, val text: String, /** As the publisher names them. */ val speaker: String? = null)

    /** Written by the publisher, written by YouTube, or heard on this phone. */
    @Serializable
    enum class Origin(val title: String) {
        @SerialName("published") PUBLISHED("发布者提供的字幕或文字稿"),
        @SerialName("automatic") AUTOMATIC("YouTube 自动字幕"),
        @SerialName("heard") HEARD("在这台设备上转写"),
    }

    /** The names in the publisher's own text, if it names nearly everyone. */
    internal val named: SpeakerLabels.Found?
        get() = if (parts.count { it.speaker != null } * 10 < parts.size * 8 || parts.mapNotNullTo(HashSet()) { it.speaker }.size !in 2..40) null
        else SpeakerLabels.Found(true, parts.map { it.speaker ?: SpeakerLabels.UNKNOWN })

    /** The same words, without a part that is longer than a few pages. Cut after a sentence where there is one. */
    fun inPieces(most: Int = 3000): Transcript = if (parts.none { it.text.length > 2 * most }) this else copy(parts = parts.flatMap { part ->
        if (part.text.length <= 2 * most) return@flatMap listOf(part)
        val pieces = mutableListOf<Part>()
        var place = 0
        while (place < part.text.length) {
            var end = minOf(place + most, part.text.length)
            if (end < part.text.length) {
                val stop = part.text.lastIndexOfAny(ENDS, end - 1)
                if (stop > place + most / 2) end = stop + 1 else if (part.text[end].isLowSurrogate()) end -= 1
            }
            part.text.substring(place, end).trim().let { if (it.isNotEmpty()) pieces += part.copy(text = it) }
            place = end
        }
        pieces
    })

    internal class Line(at: Double, val text: String, speaker: String? = null, val isTurn: Boolean = false) {
        /** A time that no episode has would not fit into a whole number later. */
        val at = if (at.isFinite()) at.coerceIn(0.0, 359_999.0) else 0.0
        /** Every name goes into every question to the model. */
        val speaker = speaker?.firstPoints(60)
    }

    companion object {
        private val ENDS = "。！？.!?；;\n".toCharArray()
        private val VOICE = Regex("<v(?:\\.[^\\s<>]*)?[ \\t]+([^<>\\s][^<>]*)>")
        private val TAG = Regex("<[^<>]*>")

        private fun isChinese(char: Char?) = char != null && (char in '\u3000'..'\u303f' || char in '\u3400'..'\u9fff' || char in '\uf900'..'\ufaff' || char in '\uff00'..'\uffef')

        /** Puts short lines together until a pause, another speaker, or about 480 characters. */
        internal fun parts(lines: List<Line>): List<Part> {
            val parts = mutableListOf<Part>()
            val text = StringBuilder()
            var start = 0.0
            var before: Line? = null
            fun end() {
                if (text.isNotEmpty()) parts += Part(start, text.toString(), before?.speaker)
                text.clear()
            }
            for (line in lines) {
                before?.let { if (line.isTurn || line.speaker != it.speaker || line.at - it.at > maxOf(4.0, it.text.length / 4.0) || text.length > 480) end() }
                if (text.isEmpty()) start = line.at else if (!isChinese(text.last()) || !isChinese(line.text.firstOrNull())) text.append(' ')
                text.append(line.text)
                before = line
            }
            end()
            return parts
        }

        /** "1:02:03.456", "02:03,456" or seconds. */
        private fun time(text: String): Double? {
            val parts = text.trim().take(40).replace(',', '.').split(':').map { it.toDoubleOrNull() ?: return null }
            return if (parts.size > 3) null else parts.fold(0.0) { sum, part -> sum * 60 + part }
        }

        /** WebVTT and SubRip. Automatic captions roll: the first line of a cue repeats the last one of the cue before. */
        internal fun cues(text: String): List<Line> {
            val lines = mutableListOf<Line>()
            var last = ""
            var at: Double? = null
            for (row in SparkText.normalizeLineEndings(text).lineSequence()) {
                val arrow = row.indexOf("-->")
                if (arrow >= 0) { at = time(row.substring(0, arrow)); continue }
                val start = at ?: continue
                if (row.isEmpty()) { at = null; continue }
                val voice = if (row.length > 4000) null else VOICE.find(row)?.groupValues?.get(1)?.trim()
                var words = FeedText.entities(row.replace(TAG, "")).split(' ', '\t', '\u00a0', '\u3000').filter { it.isNotEmpty() }.joinToString(" ")
                val isTurn = words.startsWith(">>")
                if (isTurn) words = words.trimStart('>', ' ')
                if (words.isEmpty() || words == last) continue
                lines += Line(start, words, voice ?: lines.lastOrNull()?.takeIf { it.at == start }?.speaker, isTurn)
                last = words
            }
            return lines
        }

        // Encodings

        private fun strict(data: ByteArray, charset: Charset): String? = try {
            charset.newDecoder().onMalformedInput(CodingErrorAction.REPORT).onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(data)).toString()
        } catch (_: CharacterCodingException) { null }

        /** The most common letters of texts in simplified and traditional Chinese. Read in a wrong encoding a text has hardly any of them. */
        private const val COMMON = "的一是不了人我在有他这中大来上国个到说们为子和你地出道也时年得就那要下以生会自着去之过家学对可里后小么心多天而能好都然没日于起还发成事只作当想看文无开手十用主行方又如前所本见经头面公同三已老从动两长" +
            "這個來國說們為時會後過對裡麼樂沒還發當開經頭動兩長"

        /** Files of captions often say nothing about their encoding. Null for what is no text. */
        internal fun decoded(data: ByteArray): String? {
            fun at(place: Int) = data.getOrElse(place) { 1 }.toInt() and 255
            if (at(0) == 0xFF && at(1) == 0xFE || at(0) == 0xFE && at(1) == 0xFF) return String(data, Charsets.UTF_16).takeIf(::isText)
            strict(data, Charsets.UTF_8)?.let { return it.removePrefix("\uFEFF").takeIf(::isText) }
            // Two bytes for every letter leave every second one empty where the text is Latin.
            if (data.size >= 4 && (at(1) == 0 && at(3) == 0 || at(0) == 0 && at(2) == 0)) return String(data, if (at(1) == 0) Charsets.UTF_16LE else Charsets.UTF_16BE).takeIf(::isText)
            fun score(text: String) = text.count { it in COMMON || it in '\u3041'..'\u3096' }
            return listOf("GB18030", "Big5", "Shift_JIS").mapNotNull { strict(data, Charset.forName(it)) }.maxByOrNull(::score)?.takeIf { score(it) * 20 > it.count { char -> char > '\u007f' } }
                // A few broken letters do no harm.
                ?: strict(data, Charset.forName("windows-1252"))?.takeIf(::isText) ?: String(data).takeIf(::isText)
        }

        private fun isText(text: String) = text.count { it == '\uFFFD' || it == '\u0000' } * 100L <= text.length

        /** The text that a podcast offers with its episode. Null when it holds none. */
        internal fun published(data: ByteArray, language: String? = null, seconds: Int = 0, check: () -> Unit = {}): Transcript? {
            val text = decoded(data) ?: return null
            val value = if (text.trimStart().firstOrNull() !in listOf('{', '[')) null else elementOrNull(text)
            val parts = when {
                value != null -> parts(rows(value))
                "-->" in text -> parts(cues(text))
                else -> SpeechScript.paragraphs(FeedText.markdown(text, null)).map { check(); Part(0.0, ArticleText.plain(it)) }.filter { it.text.isNotEmpty() }
            }
            // A page that asks for a login is no transcript. Even a slow talk has more than one word in two seconds.
            if (parts.sumOf { it.text.length } < maxOf(200, seconds)) return null
            return Transcript(parts, language ?: language(parts.take(40).joinToString("\n") { it.text }), Origin.PUBLISHED)
        }

        private fun rows(value: JsonElement): List<Line> {
            fun JsonObject.word(name: String) = this[name] as? JsonPrimitive
            return (value as? JsonArray ?: (value as? JsonObject)?.get("segments") as? JsonArray).orEmpty().filterIsInstance<JsonObject>().mapNotNull { row ->
                val words = (row.word("body") ?: row.word("text"))?.contentOrNull?.trim().orEmpty()
                if (words.isEmpty()) null else Line((row.word("startTime") ?: row.word("start"))?.doubleOrNull ?: 0.0, words, row.word("speaker")?.contentOrNull?.ifEmpty { null })
            }
        }

        // Languages

        private val WORDS = mapOf(
            "en" to "the and of to is that it you for was with this have are not",
            "es" to "que los las una por con para como pero está más muy esto porque",
            "fr" to "les des est une que pour dans pas vous nous avec c'est sur mais",
            "de" to "der die und das ist nicht ich ein wir mit auf auch eine zu",
            "pt" to "que não uma com para os mais como mas foi isso você está em",
            "it" to "che di non una per sono della con questo come anche più gli è",
            "nl" to "het een van dat niet ik en zijn voor met maar ook wat deze",
            "sv" to "och att det som är inte jag på för med den av har om",
            "pl" to "się nie jest że na to jak ale tak czy przez dla co był",
            "tr" to "bir ve bu için çok ama değil gibi daha olarak ne var sonra kadar",
            "vi" to "và của là không có những một được cho người trong này với các",
            "id" to "yang dan di itu dengan untuk tidak ini dari dalam akan pada juga saya",
        ).mapValues { it.value.split(' ').toSet() }

        /** Which language a text is written in. It only chooses the words of a prompt and the language to listen for. */
        fun language(text: String): String {
            val sample = text.take(4000)
            val letters = sample.filter { it.isLetter() }
            if (letters.isEmpty()) return "en"
            fun share(vararg ranges: CharRange) = letters.count { char -> ranges.any { char in it } }.toDouble() / letters.length
            if (share('\u3041'..'\u30ff') > 0.1) return "ja"
            if (share('\uac00'..'\ud7a3', '\u1100'..'\u11ff') > 0.3) return "ko"
            // Names in Latin letters are common in Chinese, and a word there takes as many letters as a sentence here.
            if (share('\u3400'..'\u9fff') > 0.2) return if (letters.count { it in "這個來國說們時會後過對麼樂沒還發當開經頭動兩長" } * 50 > letters.length) "zh-Hant" else "zh-Hans"
            for ((name, range) in listOf("th" to '\u0e00'..'\u0e7f', "ar" to '\u0600'..'\u06ff', "he" to '\u0590'..'\u05ff', "hi" to '\u0900'..'\u097f', "el" to '\u0370'..'\u03ff')) if (share(range) > 0.3) return name
            if (share('\u0400'..'\u04ff') > 0.3) return if (letters.count { it in "іїєґІЇЄҐ" } * 100 > letters.length) "uk" else "ru"
            val said = sample.lowercase().split(Regex("[^\\p{L}'’]+")).map { it.replace('’', '\'') }
            return WORDS.maxByOrNull { (_, known) -> said.count(known::contains) }!!.takeIf { (_, known) -> said.any(known::contains) }?.key ?: "en"
        }
    }
}

/** Writes down on this phone what is said in an audio file. Android and not this module knows how. */
fun interface Listener {
    /** The words are shown to the person. */
    class Refused(message: String) : Exception(message)

    /** It goes on when Spark is in front again. What was heard so far is kept. */
    class Paused(message: String) : Exception(message)

    /** Nobody wants the audio any more, so whatever is kept of it goes away. */
    suspend fun forget() {}

    /** Loads the audio, listens, and takes the file away again. The parts may be as short as they come. [tell] says how far it is, from any thread. */
    suspend fun hear(audio: String, language: String, tell: (String) -> Unit): List<Transcript.Part>
}
