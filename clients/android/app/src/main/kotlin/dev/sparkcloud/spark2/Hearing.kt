package dev.sparkcloud.spark2

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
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
import dev.sparkcloud.spark2.core.replace
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/** Writes down the audio of an episode with the speech recognition that Android has on the device. Nothing of it goes to a server. */
@RequiresApi(33)
class Hearing(private val context: Context, private val isOffline: () -> Boolean, private val isInFront: () -> Boolean) : Listener {
    private val folder = File(context.cacheDir, "heard")

    override suspend fun hear(audio: String, language: String, tell: (String) -> Unit): List<Transcript.Part> {
        val wanted = if (language.startsWith("zh")) if (language.startsWith("zh-Hant")) "zh-TW" else "zh-CN" else if (language.startsWith("en")) "en-US" else language
        prepare(wanted, tell)
        val file = File(folder, "audio")
        val progress = withContext(Dispatchers.IO) { Progress.kept(folder, audio, wanted) }
        if (progress.isNew) {
            tell("正在下载音频")
            // Only one is kept at a time.
            forget()
            val part = File(folder, "part")
            withContext(Dispatchers.IO) { folder.mkdirs() }
            try { WebLoader.save(audio, part) { tell("正在下载音频，$it%") } }
            catch (_: WebLoader.NoRoom) { forget(); throw Listener.Refused("剩余空间不够，没有下载音频。") }
            catch (_: WebLoader.TooLarge) { forget(); throw Listener.Refused("音频文件太大，没有下载。") }
            catch (problem: IOException) {
                if (problem !is WebLoader.Refused && isOffline()) throw PageReader.Offline()
                throw Listener.Refused("音频没有下载下来，请检查网络后重试。")
            }
            withContext(Dispatchers.IO) { part.renameTo(file); progress.keep(folder) }
        }
        tell("正在转写")
        return write(file, wanted, progress, tell)
    }

    override suspend fun forget() = withContext(NonCancellable + Dispatchers.IO) { folder.deleteRecursively(); Unit }

    private fun wish(language: String) = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
        .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM).putExtra(RecognizerIntent.EXTRA_LANGUAGE, language)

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

    /** Where the listening stands, over several sessions with the recognizer and, in a file, over several starts of Spark. */
    private class Progress(private val audio: String, private val language: String) {
        val lines = mutableListOf<Transcript.Part>()
        /** Whether the audio is still to be loaded. */
        var isNew = true
        /** Samples that a recognizer has taken, or that wait for it in the pipe. */
        @Volatile var sent = 0L
        @Volatile var isAllSent = false
        /** Everything is written. Whoever asks once more wants it anew. */
        var isDone = false
        /** What was taken when the last words came. */
        var heard = 0L
        /** A recognizer has read more than fits into the pipe, so it does know files. */
        var isRead = false
        val seconds get() = sent.toDouble() / SpeechSound.RATE

        /** Waits, so call it from a thread of its own, with the [lines] of the main thread. */
        fun keep(folder: File, lines: List<Transcript.Part> = this.lines) = try {
            val text = JSONObject().put("audio", audio).put("language", language).put("at", if (isDone) 0 else heard).put("lines", JSONArray((if (isDone) emptyList() else lines).map { JSONArray(listOf(it.at, it.text)) })).toString()
            File(folder, "kept.json").replace(text.toByteArray())
        } catch (_: IOException) {
            // Then the next start begins again.
        }

        companion object {
            fun kept(folder: File, audio: String, language: String): Progress {
                val new = Progress(audio, language)
                val kept = try { JSONObject(File(folder, "kept.json").readText()) } catch (_: IOException) { return new } catch (_: JSONException) { return new }
                if (kept.optString("audio") != audio || !File(folder, "audio").exists()) return new
                new.isNew = false
                // The same audio, but heard in another language.
                if (kept.optString("language") != language) return new
                val lines = kept.optJSONArray("lines") ?: return new
                for (place in 0 until lines.length()) lines.optJSONArray(place)?.let { new.lines += Transcript.Part(it.optDouble(0, 0.0), it.optString(1)) }
                new.heard = kept.optLong("at")
                new.isRead = new.heard > 0
                return new
            }
        }
    }

    private sealed interface End {
        data object Over : End
        class Failed(val error: Int) : End
        /** The recognizer does not read what it is given. */
        data object Deaf : End
        /** It has not moved for a long time. */
        data object Stuck : End
        /** The file could not be decoded any further. */
        data object Broken : End
    }

    private suspend fun write(file: File, language: String, progress: Progress, tell: (String) -> Unit): List<Transcript.Part> {
        var sound: Sound? = null
        /** Some words of the last two seconds may come twice, which is better than a hole. */
        suspend fun open(from: Long) = withContext(Dispatchers.IO) { sound?.close(); Sound(file, maxOf(0, from)) }.also { sound = it; progress.sent = it.start; progress.isAllSent = false }
        try {
            var now = try { open(progress.heard - PIPE) } catch (refused: Listener.Refused) { forget(); throw refused }
            fun share() { if (now.seconds > 0) tell("正在转写，${(progress.seconds * 100 / now.seconds).toInt().coerceIn(0, 99)}%") }
            var best = progress.heard
            var idle = 0
            while (true) {
                share()
                val end = listen(now, language, progress, ::share)
                val error = (end as? End.Failed)?.error
                // A long pause or music ends a session of some recognizers, and the rest is still to come.
                val isHeard = end == End.Over || error == SpeechRecognizer.ERROR_NO_MATCH || error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT
                if (isHeard) {
                    progress.heard = progress.sent
                    if (progress.isAllSent) { progress.isDone = true; return progress.lines }
                }
                if (progress.heard - best >= SpeechSound.RATE) { best = progress.heard; idle = 0 } else idle += 1
                when {
                    end == End.Deaf -> { forget(); throw Listener.Refused("这台设备自带的语音识别不能转写音频文件。") }
                    isHeard -> if (idle == 5) throw Listener.Refused("系统的语音识别一再中断，没有写完。重试会接着写。")
                    // It took everything and then said nothing more, twice.
                    end == End.Stuck && progress.isAllSent && idle >= 2 -> { progress.isDone = true; return progress.lines }
                    end == End.Stuck -> if (idle == 5) throw Listener.Refused("系统的语音识别没有回应。重试会接着写。") else now = open(progress.heard - PIPE)
                    end == End.Broken -> {
                        if (idle == 5) throw Listener.Refused("音频文件有一段读不出来，没有写完。")
                        // Some seconds of the file may be damaged.
                        val place = progress.sent + if (idle > 1) (idle - 1) * 5L * SpeechSound.RATE else 0
                        if (idle > 1) progress.heard = place
                        now = open(place)
                    }
                    error == SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED || error == SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE -> throw Listener.Refused(words(error))
                    error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS ->
                        if (isInFront() || context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) throw Listener.Refused(words(error))
                        else throw Listener.Paused("系统只让前面的应用转写，回到 Spark 时接着做")
                    else -> {
                        if (idle == 5) throw Listener.Refused(words(error ?: 0))
                        // It may be busy with another app, or start again after a fault. What it took and did not tell comes again.
                        delay(idle * 3_000L)
                        now = open(progress.heard - PIPE)
                    }
                }
            }
        } finally {
            val lines = progress.lines.toList()
            withContext(NonCancellable + Dispatchers.IO) {
                sound?.close()
                if (file.exists()) progress.keep(folder, lines)
            }
        }
    }

    private fun words(error: Int) = when (error) {
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "系统没有让 Spark 转写。请在系统设置里允许 Spark 使用麦克风权限，并在转写开始时留在 Spark 里。Spark 不会打开麦克风。"
        SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED, SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE -> "这台设备还没有这种语言的转写语言包。请在系统设置的语音识别里下载后重试。"
        SpeechRecognizer.ERROR_RECOGNIZER_BUSY, SpeechRecognizer.ERROR_TOO_MANY_REQUESTS -> "系统的语音识别正在忙。重试会接着写。"
        else -> "系统的语音识别中断了（$error）。重试会接着写。"
    }

    /** One session with the recognizer. It ends with the sound, or earlier when the recognizer wants that. */
    private suspend fun listen(sound: Sound, language: String, progress: Progress, moved: () -> Unit): End = withContext(Dispatchers.Main) {
        coroutineScope {
            val (output, input) = ParcelFileDescriptor.createPipe()
            val done = CompletableDeferred<End>()
            val recognizer = SpeechRecognizer.createOnDeviceSpeechRecognizer(context)
            val begin = progress.sent
            // At most this much lies in the pipe while nobody reads.
            fun isReading(): Boolean { if (progress.isAllSent || progress.sent - begin > PIPE) progress.isRead = true; return progress.isRead }
            var kept = System.nanoTime()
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
                if (System.nanoTime() - kept > 30_000_000_000) {
                    kept = System.nanoTime()
                    val lines = progress.lines.toList()
                    launch(Dispatchers.IO) { progress.keep(folder, lines) }
                }
            }
            recognizer.setRecognitionListener(object : RecognitionListener {
                override fun onSegmentResults(segmentResults: Bundle) = take(segmentResults)
                override fun onEndOfSegmentedSession() { done.complete(End.Over) }
                override fun onResults(results: Bundle?) { take(results); done.complete(End.Over) }
                override fun onError(error: Int) {
                    // One that hears nothing before it has read anything listens to the room.
                    val isSilence = error == SpeechRecognizer.ERROR_NO_MATCH || error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT
                    done.complete(if (isSilence && !isReading()) End.Deaf else End.Failed(error))
                }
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
                    val start = System.nanoTime()
                    var given = 0L
                    while (true) {
                        val part = sound.next { ensureActive() } ?: break
                        var place = 0
                        while (place < part.size) {
                            // Never waits inside a write, because the other side may hold the pipe without reading it.
                            if (!isActive) { sound.back(part.copyOfRange(place, part.size)); return@launch }
                            // A recognizer that gets the sound faster than it can follow leaves out whole sentences and does not say so.
                            val early = given * 1000 / (SpeechSound.RATE * PACE) - (System.nanoTime() - start) / 1_000_000
                            if (early > 0) { try { delay(minOf(early, 200)) } catch (_: CancellationException) {}; continue }
                            if (Os.poll(pipe, 200) == 0) continue
                            val size = try { Os.write(input.fileDescriptor, part, place, minOf(4096, part.size - place)) } catch (_: ErrnoException) { sound.back(part.copyOfRange(place, part.size)); return@launch }
                            place += size
                            progress.sent += size / 2
                            given += size / 2
                        }
                    }
                    progress.isAllSent = true
                    input.close()
                } catch (_: Listener.Refused) { done.complete(End.Broken) }
            }
            val watch = launch {
                delay(DEAF)
                if (!isReading()) done.complete(End.Deaf)
                while (true) {
                    val sent = progress.sent
                    val count = progress.lines.size
                    delay(STUCK)
                    if (progress.sent == sent && progress.lines.size == count) done.complete(End.Stuck)
                }
            }
            try { done.await() } finally {
                watch.cancel()
                recognizer.destroy()
                withContext(NonCancellable + Dispatchers.IO) {
                    feeder.cancelAndJoin()
                    // Nobody has heard what still lies in the pipe.
                    val rest = rest(output)
                    if (rest.isNotEmpty()) {
                        sound.back(rest)
                        progress.sent -= rest.size / 2
                        progress.isAllSent = false
                    }
                    output.close()
                    input.close()
                }
            }
        }
    }

    private fun rest(pipe: ParcelFileDescriptor): ByteArray {
        val all = ByteArrayOutputStream()
        val part = ByteArray(65_536)
        val state = arrayOf(StructPollfd().apply { fd = pipe.fileDescriptor; events = OsConstants.POLLIN.toShort() })
        try {
            while (Os.poll(state, 0) > 0 && state[0].revents.toInt() and OsConstants.POLLIN != 0) {
                val size = Os.read(pipe.fileDescriptor, part, 0, part.size)
                if (size <= 0) break
                all.write(part, 0, size)
            }
        } catch (_: ErrnoException) {}
        // Whole samples only.
        return all.toByteArray().let { it.copyOf(it.size / 2 * 2) }
    }

    /** The sound of an audio file, piece by piece, as the recognizer wants it. */
    private class Sound(file: File, from: Long) {
        private val extractor = MediaExtractor()
        private var codec: MediaCodec? = null
        private val info = MediaCodec.BufferInfo()
        private var mixer: SpeechSound? = null
        private var channels = 1
        private var isRead = false
        private var isOver = false
        private val waiting = ArrayDeque<ByteArray>()
        val seconds: Double
        /** The sample at which it begins. */
        var start = 0L
            private set

        init {
            try {
                extractor.setDataSource(file.path)
                val track = (0 until extractor.trackCount).firstOrNull { extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true } ?: throw IOException("no audio")
                extractor.selectTrack(track)
                val format = extractor.getTrackFormat(track)
                seconds = if (format.containsKey(MediaFormat.KEY_DURATION)) format.getLong(MediaFormat.KEY_DURATION) / 1e6 else 0.0
                if (from > 0) {
                    extractor.seekTo(from * 1_000_000 / SpeechSound.RATE, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                    start = maxOf(0, extractor.sampleTime) * SpeechSound.RATE / 1_000_000
                }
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

        /** Comes again before everything else. */
        fun back(part: ByteArray) { if (part.isNotEmpty()) waiting.addFirst(part) }

        /** Null at the end. [check] throws when nobody waits any more. */
        fun next(check: () -> Unit): ByteArray? {
            waiting.removeFirstOrNull()?.let { return it }
            return try { decoded(check) } catch (stopped: CancellationException) { throw stopped } catch (_: RuntimeException) { throw Listener.Refused(UNKNOWN) }
        }

        private fun decoded(check: () -> Unit): ByteArray? {
            val codec = codec ?: return null
            val begin = System.nanoTime()
            while (!isOver) {
                check()
                // Some damaged files leave a decoder without a word.
                if (System.nanoTime() - begin > 20_000_000_000) throw Listener.Refused(UNKNOWN)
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
        /** How many times faster than it is spoken the sound goes to the recognizer. */
        private const val PACE = 4
        /** Samples. A pipe holds 65,536 bytes. */
        private const val PIPE = 32_768 + 8_192
        /** Milliseconds until a recognizer has begun to read. */
        private const val DEAF = 12_000L
        private const val STUCK = 90_000L
    }
}

/** Null when this device cannot write down what is said. */
fun listener(context: Context, isOffline: () -> Boolean, isInFront: () -> Boolean): Listener? =
    if (Build.VERSION.SDK_INT >= 33 && SpeechRecognizer.isOnDeviceRecognitionAvailable(context)) Hearing(context, isOffline, isInFront) else null
