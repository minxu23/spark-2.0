package dev.sparkcloud.spark2

import android.content.Context
import android.content.Intent
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Build
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.speech.ModelDownloadListener
import android.speech.RecognitionListener
import android.speech.RecognitionPart
import android.speech.RecognitionSupport
import android.speech.RecognitionSupportCallback
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import androidx.annotation.RequiresApi
import dev.sparkcloud.spark2.core.Listener
import dev.sparkcloud.spark2.core.PageReader
import dev.sparkcloud.spark2.core.SpeechSound
import dev.sparkcloud.spark2.core.Transcript
import dev.sparkcloud.spark2.core.WebLoader
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** Writes down the audio of an episode with the speech recognition that Android has on the device. Nothing of it goes to a server. */
@RequiresApi(33)
class Hearing(private val context: Context, private val isOffline: () -> Boolean) : Listener {
    override suspend fun hear(audio: String, language: String, tell: (String) -> Unit): List<Transcript.Part> {
        val wanted = if (language.startsWith("zh")) if (language.startsWith("zh-Hant")) "zh-TW" else "zh-CN" else if (language.startsWith("en")) "en-US" else language
        prepare(wanted, tell)
        val folder = File(context.cacheDir, "heard")
        val file = File(folder, "audio")
        try {
            tell("正在下载音频")
            withContext(Dispatchers.IO) { folder.deleteRecursively(); folder.mkdirs() }
            try { WebLoader.save(audio, file) { tell("正在下载音频，$it%") } }
            catch (_: WebLoader.NoRoom) { throw Listener.Refused("剩余空间不够，没有下载音频。") }
            catch (_: WebLoader.TooLarge) { throw Listener.Refused("音频文件太大，没有下载。") }
            catch (problem: IOException) {
                if (problem !is WebLoader.Refused && isOffline()) throw PageReader.Offline()
                throw Listener.Refused("音频没有下载下来，网站没有正常回应。")
            }
            tell("正在转写")
            return write(file, wanted, tell)
        } finally { withContext(NonCancellable + Dispatchers.IO) { folder.deleteRecursively() } }
    }

    private fun wish(language: String) = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
        .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM).putExtra(RecognizerIntent.EXTRA_LANGUAGE, language)

    private class Missing : Exception()

    /** Before anything is loaded: whether the device knows the language. */
    private suspend fun prepare(language: String, tell: (String) -> Unit) = withContext(Dispatchers.Main) {
        val recognizer = SpeechRecognizer.createOnDeviceSpeechRecognizer(context)
        try {
            val found = CompletableDeferred<RecognitionSupport?>()
            recognizer.checkRecognitionSupport(wish(language), context.mainExecutor, object : RecognitionSupportCallback {
                override fun onSupportResult(support: RecognitionSupport) { found.complete(support) }
                override fun onError(error: Int) { found.complete(null) }
            })
            // Some devices do not tell. Then the attempt shows it.
            val support = withTimeoutOrNull(20_000) { found.await() } ?: return@withContext
            fun knows(all: List<String>) = all.any { matches(it, language) }
            if (knows(support.installedOnDeviceLanguages)) return@withContext
            if (!knows(support.supportedOnDeviceLanguages) && !knows(support.pendingOnDeviceLanguages))
                throw Listener.Refused("这台设备不能在本机转写${Locale.forLanguageTag(language).getDisplayLanguage(Locale.CHINA)}节目。")
            tell("正在等系统下载转写用的语言包")
            if (Build.VERSION.SDK_INT >= 34) {
                val done = CompletableDeferred<Boolean>()
                recognizer.triggerModelDownload(wish(language), context.mainExecutor, object : ModelDownloadListener {
                    override fun onProgress(completedPercent: Int) = tell("正在下载转写用的语言包，$completedPercent%")
                    override fun onSuccess() { done.complete(true) }
                    override fun onScheduled() { done.complete(false) }
                    override fun onError(error: Int) { done.complete(false) }
                })
                if (withTimeoutOrNull(15 * 60_000) { done.await() } == true) return@withContext
            } else recognizer.triggerModelDownload(wish(language))
            throw Listener.Refused("系统还要下载转写用的语言包。请过几分钟再试，也可以在系统设置的语音识别里下载。")
        } finally { recognizer.destroy() }
    }

    /** Some systems write "cmn-Hans-CN" for what others call "zh-CN". */
    private fun matches(found: String, wanted: String): Boolean {
        val one = Locale.forLanguageTag(found.replace('_', '-'))
        val other = Locale.forLanguageTag(wanted)
        fun language(locale: Locale) = if (locale.language == "cmn") "zh" else locale.language
        // A person who speaks another kind of English is understood too.
        return language(one) == language(other) && (language(other) != "zh" || one.country.isEmpty() || one.country == other.country)
    }

    /** Where the listening stands, over several sessions with the recognizer. */
    private class Progress {
        val lines = mutableListOf<Transcript.Part>()
        /** Samples that a recognizer has taken. */
        @Volatile var sent = 0L
        @Volatile var isAllSent = false
        /** What was taken when the last words came. */
        var heard = 0L
        val seconds get() = sent.toDouble() / SpeechSound.RATE
    }

    private sealed interface End {
        data object Over : End
        class Failed(val error: Int) : End
        /** The recognizer does not read what it is given. */
        data object Deaf : End
    }

    private suspend fun write(file: File, language: String, tell: (String) -> Unit): List<Transcript.Part> {
        val sound = withContext(Dispatchers.IO) { Sound(file) }
        try {
            val progress = Progress()
            var idle = 0
            while (true) {
                val before = progress.sent
                val end = listen(sound, language, progress) { if (sound.seconds > 0) tell("正在转写，${(progress.seconds * 100 / sound.seconds).toInt().coerceIn(0, 99)}%") }
                if (end == End.Deaf) throw Listener.Refused("这台设备自带的语音识别不能转写音频文件。")
                val error = (end as? End.Failed)?.error
                // A long pause or music ends a session of some recognizers, and the rest is still to come.
                if (error != null && error !in listOf(SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT)) throw Listener.Refused(words(error))
                if (progress.isAllSent) return progress.lines
                idle = if (progress.sent - before < SpeechSound.RATE) idle + 1 else 0
                if (idle == 5) throw Listener.Refused("系统的语音识别一再中断，没有写完。请稍后重试。")
            }
        } finally { withContext(NonCancellable + Dispatchers.IO) { sound.close() } }
    }

    private fun words(error: Int) = when (error) {
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "系统没有让 Spark 转写。请在系统设置里允许 Spark 使用麦克风权限，并在转写开始时留在 Spark 里。Spark 不会打开麦克风。"
        SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED, SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE -> "这台设备还没有这种语言的转写语言包。请在系统设置的语音识别里下载后重试。"
        SpeechRecognizer.ERROR_RECOGNIZER_BUSY, SpeechRecognizer.ERROR_TOO_MANY_REQUESTS -> "系统的语音识别正在忙，请稍后重试。"
        else -> "系统的语音识别中断了（$error），请重试。"
    }

    /** One session with the recognizer. It ends with the sound, or earlier when the recognizer wants that. */
    private suspend fun listen(sound: Sound, language: String, progress: Progress, moved: () -> Unit): End = withContext(Dispatchers.Main) {
        coroutineScope {
            val (output, input) = ParcelFileDescriptor.createPipe()
            val done = CompletableDeferred<End>()
            val recognizer = SpeechRecognizer.createOnDeviceSpeechRecognizer(context)
            val begin = progress.sent
            // At most this much lies in the pipe while nobody reads.
            fun isReading() = progress.isAllSent || progress.sent - begin > PIPE
            fun take(results: Bundle?) {
                // Else these words would come from the microphone, which some recognizers open when they do not know files.
                if (!isReading()) { done.complete(End.Deaf); return }
                val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()?.trim().orEmpty()
                val first = if (Build.VERSION.SDK_INT < 34) 0 else results?.getParcelableArrayList(SpeechRecognizer.RECOGNITION_PARTS, RecognitionPart::class.java)?.firstOrNull()?.timestampMillis ?: 0
                val told = if (first > 0) begin.toDouble() / SpeechSound.RATE + first / 1000.0 else null
                val earliest = progress.lines.lastOrNull()?.at ?: 0.0
                val at = (told ?: (progress.heard.toDouble() / SpeechSound.RATE)).coerceIn(earliest, maxOf(earliest, progress.seconds))
                progress.heard = progress.sent
                if (text.isNotEmpty()) progress.lines += Transcript.Part(at, text)
                moved()
            }
            recognizer.setRecognitionListener(object : RecognitionListener {
                override fun onSegmentResults(segmentResults: Bundle) = take(segmentResults)
                override fun onEndOfSegmentedSession() { done.complete(End.Over) }
                override fun onResults(results: Bundle?) { take(results); done.complete(End.Over) }
                override fun onError(error: Int) { done.complete(End.Failed(error)) }
                override fun onReadyForSpeech(params: Bundle?) {}
                override fun onBeginningOfSpeech() {}
                override fun onRmsChanged(rmsdB: Float) {}
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onEndOfSpeech() {}
                override fun onPartialResults(partialResults: Bundle?) {}
                override fun onEvent(eventType: Int, params: Bundle?) {}
            })
            recognizer.startListening(wish(language)
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, output)
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1)
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, SpeechSound.RATE)
                .putExtra(RecognizerIntent.EXTRA_SEGMENTED_SESSION, RecognizerIntent.EXTRA_AUDIO_SOURCE)
                .putExtra(RecognizerIntent.EXTRA_ENABLE_FORMATTING, RecognizerIntent.FORMATTING_OPTIMIZE_QUALITY)
                .putExtra(RecognizerIntent.EXTRA_REQUEST_WORD_TIMING, true))
            val feeder = launch(Dispatchers.IO) {
                try {
                    val pipe = arrayOf(StructPollfd().apply { fd = input.fileDescriptor; events = OsConstants.POLLOUT.toShort() })
                    while (true) {
                        val part = sound.next() ?: break
                        var place = 0
                        while (place < part.size) {
                            // Never waits inside a write, because the other side may hold the pipe without reading it.
                            if (!isActive) return@launch
                            if (Os.poll(pipe, 200) == 0) continue
                            val size = Os.write(input.fileDescriptor, part, place, minOf(4096, part.size - place))
                            place += size
                            progress.sent += size / 2
                        }
                    }
                    progress.isAllSent = true
                    input.close()
                } catch (_: ErrnoException) {
                    // The recognizer has ended, and the next session goes on from here.
                } catch (refused: Listener.Refused) { done.completeExceptionally(refused) }
            }
            val watch = launch {
                delay(DEAF)
                if (!isReading()) done.complete(End.Deaf)
                while (true) {
                    val sent = progress.sent
                    val count = progress.lines.size
                    delay(STUCK)
                    if (progress.sent == sent && progress.lines.size == count) done.complete(if (progress.isAllSent) End.Over else End.Failed(SpeechRecognizer.ERROR_SPEECH_TIMEOUT))
                }
            }
            try { done.await() } finally {
                watch.cancel()
                recognizer.destroy()
                output.close()
                withContext(NonCancellable) { feeder.cancelAndJoin() }
                input.close()
            }
        }
    }

    /** The sound of an audio file, piece by piece, as the recognizer wants it. */
    private class Sound(file: File) {
        private val extractor = MediaExtractor()
        private var codec: MediaCodec? = null
        private val info = MediaCodec.BufferInfo()
        private var mixer: SpeechSound? = null
        private var channels = 1
        private var isRead = false
        private var isOver = false
        val seconds: Double

        init {
            try {
                extractor.setDataSource(file.path)
                val track = (0 until extractor.trackCount).firstOrNull { extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true } ?: throw IOException("no audio")
                extractor.selectTrack(track)
                val format = extractor.getTrackFormat(track)
                seconds = if (format.containsKey(MediaFormat.KEY_DURATION)) format.getLong(MediaFormat.KEY_DURATION) / 1e6 else 0.0
                codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!).apply { configure(format, null, null, 0); start() }
                use(format)
            } catch (_: IOException) {
                close()
                throw Listener.Refused(UNKNOWN)
            } catch (_: RuntimeException) {
                // The decoders tell of a broken file in many ways.
                close()
                throw Listener.Refused(UNKNOWN)
            }
        }

        private fun use(format: MediaFormat) {
            channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            mixer = SpeechSound(format.getInteger(MediaFormat.KEY_SAMPLE_RATE), channels)
        }

        /** Null at the end. */
        fun next(): ByteArray? = try { decoded() } catch (_: RuntimeException) { throw Listener.Refused(UNKNOWN) }

        private fun decoded(): ByteArray? {
            val codec = codec ?: return null
            while (!isOver) {
                if (!isRead) {
                    val place = codec.dequeueInputBuffer(10_000)
                    if (place >= 0) {
                        val size = extractor.readSampleData(codec.getInputBuffer(place)!!, 0)
                        isRead = size < 0
                        codec.queueInputBuffer(place, 0, maxOf(size, 0), maxOf(extractor.sampleTime, 0), if (isRead) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0)
                        if (!isRead) extractor.advance()
                    }
                }
                val place = codec.dequeueOutputBuffer(info, 10_000)
                if (place == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) use(codec.outputFormat)
                if (place < 0) continue
                isOver = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                val part = codec.getOutputBuffer(place)!!.run {
                    position(info.offset).limit(info.offset + info.size)
                    order(ByteOrder.nativeOrder()).asShortBuffer().let { ShortArray(it.remaining()).also(it::get) }
                }
                codec.releaseOutputBuffer(place, false)
                val mixed = mixer!!.take(part)
                if (mixed.isNotEmpty()) return ByteBuffer.allocate(mixed.size * 2).order(ByteOrder.nativeOrder()).apply { asShortBuffer().put(mixed) }.array()
            }
            return null
        }

        fun close() {
            try { codec?.release() } catch (_: RuntimeException) {}
            extractor.release()
        }
    }

    companion object {
        private const val UNKNOWN = "这个音频文件打不开，没有转写。"
        /** Samples. A pipe holds 65,536 bytes. */
        private const val PIPE = 32_768 + 8_192
        /** Milliseconds until a recognizer has begun to read. */
        private const val DEAF = 12_000L
        private const val STUCK = 90_000L
    }
}

/** Null when this device cannot write down what is said. */
fun listener(context: Context, isOffline: () -> Boolean): Listener? =
    if (Build.VERSION.SDK_INT >= 33 && SpeechRecognizer.isOnDeviceRecognitionAvailable(context)) Hearing(context, isOffline) else null
