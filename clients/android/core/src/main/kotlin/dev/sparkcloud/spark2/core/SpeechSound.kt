package dev.sparkcloud.spark2.core

/** Turns the sound of an audio file into what a speech recognizer reads: one channel of 16-bit samples, 16,000 a second. */
class SpeechSound(private val rate: Int, private val channels: Int) {
    init { require(rate > 0 && channels > 0) }

    private var heard = 0L
    private var told = 0L
    private var sum = 0L
    private var count = 0

    /** [samples] holds whole frames, one value for each channel. The answer may be shorter by less than one sample, which comes with the next call. */
    fun take(samples: ShortArray): ShortArray {
        val out = ShortArray((samples.size.toLong() / channels * RATE / rate + 2).toInt())
        var size = 0
        for (frame in 0 until samples.size / channels) {
            var all = 0
            for (channel in 0 until channels) all += samples[frame * channels + channel]
            sum += all / channels
            count += 1
            heard += 1
            val end = heard * RATE / rate
            if (told == end) continue
            // The mean of what falls into one sample keeps high tones from becoming noise.
            val value = (sum / count).toShort()
            while (told < end) { out[size++] = value; told += 1 }
            sum = 0
            count = 0
        }
        return out.copyOf(size)
    }

    companion object { const val RATE = 16_000 }
}
