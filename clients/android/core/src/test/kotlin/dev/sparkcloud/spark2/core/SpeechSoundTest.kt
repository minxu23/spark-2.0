package dev.sparkcloud.spark2.core

import kotlin.math.PI
import kotlin.math.sin
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SpeechSoundTest {
    @Test fun keepsTheLengthForEveryRate() {
        for (rate in listOf(8_000, 11_025, 16_000, 22_050, 44_100, 48_000)) for (channels in 1..2) {
            val sound = SpeechSound(rate, channels)
            // Two seconds in uneven pieces.
            var size = 0
            var left = rate * 2
            while (left > 0) {
                val frames = minOf(left, 1_153)
                size += sound.take(ShortArray(frames * channels) { 500 }.also { left -= frames }).also { part -> assertTrue(part.all { it == 500.toShort() }) }.size
            }
            assertEquals("$rate", 32_000, size)
        }
    }

    @Test fun mixesTheChannelsAndKeepsTheTone() {
        assertArrayEquals(shortArrayOf(100, -50), SpeechSound(16_000, 2).take(shortArrayOf(0, 200, -100, 0)))
        // Loud on both sides, and still inside 16 bits.
        assertArrayEquals(shortArrayOf(32_767), SpeechSound(16_000, 2).take(shortArrayOf(32_767, 32_767)))
        val tone = SpeechSound(48_000, 1).take(ShortArray(48_000) { (10_000 * sin(2 * PI * 440 * it / 48_000)).toInt().toShort() })
        assertEquals(880.0, tone.toList().zipWithNext().count { (a, b) -> (a < 0) != (b < 0) }.toDouble(), 2.0)
        assertTrue(tone.max() > 9_900)
    }
}
