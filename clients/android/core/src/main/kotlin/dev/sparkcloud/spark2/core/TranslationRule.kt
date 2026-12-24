package dev.sparkcloud.spark2.core

/**
 * Whether a translation can belong to its paragraph. The rules are those of `TranslationRule.swift`.
 * A model that skips a number shifts the rest, and nothing is better than a wrong one.
 */
internal object TranslationRule {
    /** A heading gets no full stop. What is much longer than its original belongs to more than one paragraph. */
    fun plausible(source: String, translated: String, heading: Boolean): Boolean {
        val from = SpeechScript.length(source)
        val to = SpeechScript.length(translated)
        return if (heading) '。' !in translated && to <= from * 2 + 20 else to * 100L <= from * 115L + 2500
    }

    private val SPEAKER = Regex("^\\*\\*[^*\\n]+\\*\\*[ \\t]*[:：][ \\t]*")
    private val CUE = Regex("^(?:\\[[^\\[\\]()]{1,40}\\][ \\t]*)+$")

    /** Only a cue such as 「[applause]」, which a model likes to skip. */
    fun isStageCue(paragraph: String): Boolean = CUE.matches(paragraph.trim().replaceFirst(SPEAKER, ""))

    fun isComplete(numbers: Set<Int>, count: Int) = numbers.size == count && (1..count).all(numbers::contains)
}
