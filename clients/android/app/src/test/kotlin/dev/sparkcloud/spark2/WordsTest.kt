package dev.sparkcloud.spark2

import org.junit.Assert.assertEquals
import org.junit.Test

class WordsTest {
    /** The store tells what it kept some letters later. */
    @Test fun whatComesBackLateTakesNoLettersAway() {
        val words = Words("")
        listOf("a", "ab", "abc").forEach(words::type)
        words.arrive("a")
        words.type("abcd")
        words.arrive("abc")
        words.arrive("abcd")
        assertEquals("abcd", words.text)
        words.arrive("另一台写的")
        assertEquals("另一台写的", words.text)
    }
}
