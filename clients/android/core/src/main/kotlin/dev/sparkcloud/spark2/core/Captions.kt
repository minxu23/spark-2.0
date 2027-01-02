package dev.sparkcloud.spark2.core

import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject

/** The captions of a YouTube video. The rules are those of `Captions.swift`. */
internal class Captions(private val load: FeedSource.Load) {
    /** YouTube asks for a sign-in, which this phone does not have. The video itself is fine, so it can be tried again later. */
    class Blocked(val isLimited: Boolean = false) : Exception(if (isLimited) "YouTube 暂时限流，没有打开这个视频。" else "YouTube 暂时要求登录验证，没有打开这个视频。")

    /** The programs that YouTube answers with captions, as yt-dlp names them. */
    private class Client(val number: Int, val agent: String, vararg val facts: Pair<String, String>)

    data class Track(val address: String, val language: String, val isAutomatic: Boolean)

    class Found(val words: Transcript, val hasCaptions: Boolean)

    private fun JsonObject.inner(name: String) = this[name] as? JsonObject
    private fun JsonObject.word(name: String) = (this[name] as? JsonPrimitive)?.contentOrNull

    /** What YouTube says about the video, with its captions if it has some. */
    suspend fun read(video: String): Found = try { look(video) } catch (refused: WebLoader.Refused) {
        if (refused.status == 429) throw Blocked(true)
        throw refused
    }

    private suspend fun look(video: String): Found {
        var isBlocked = false
        CLIENTS.forEachIndexed { place, client ->
            val answer = try { ask(video, client) } catch (problem: Exception) {
                // Without a network the others would not get through either.
                if (!isBlocked || SpeechScript.isEnd(problem) || problem is PageReader.Offline) throw problem
                return@forEachIndexed
            }
            val status = answer.inner("playabilityStatus")
            val state = status?.word("status")
            val reason = status?.word("reason").orEmpty()
            if (state != "OK") {
                if (asksForSignIn(state, reason) || isBlocked) { isBlocked = true; return@forEachIndexed }
                throw ModelClient.Failure("这个视频打不开。" + if (reason.isEmpty()) "" else "YouTube 的原话：" + reason.take(200))
            }
            val details = answer.inner("videoDetails")
            val tracks = answer.inner("captions")?.inner("playerCaptionsTracklistRenderer")?.get("captionTracks") as? JsonArray
            val track = choose(tracks.orEmpty().filterIsInstance<JsonObject>().mapNotNull {
                Track(it.word("baseUrl") ?: return@mapNotNull null, it.word("languageCode") ?: return@mapNotNull null, it.word("kind") == "asr")
            })
            // A client that stands in may only not show them.
            if (track == null && place > 0) return@forEachIndexed
            val parts = if (track == null) emptyList() else
                Transcript.parts(Transcript.cues(String(load.load(track.address + "&fmt=vtt", null, null, mapOf("User-Agent" to client.agent)).data)))
            return Found(Transcript(parts, track?.language.orEmpty(), if (track?.isAutomatic == false) Transcript.Origin.PUBLISHED else Transcript.Origin.AUTOMATIC,
                                    details?.word("shortDescription").orEmpty().firstPoints(3000), details?.word("title").orEmpty(),
                                    details?.word("lengthSeconds")?.toIntOrNull() ?: 0, details?.word("author").orEmpty()), parts.isNotEmpty())
        }
        throw Blocked()
    }

    private suspend fun ask(video: String, client: Client): JsonObject {
        val version = client.facts.first { it.first == "clientVersion" }.second
        val body = buildJsonObject {
            put("videoId", video)
            putJsonObject("context") { putJsonObject("client") { client.facts.forEach { (name, value) -> if (name == "androidSdkVersion") put(name, value.toInt()) else put(name, value) } } }
        }
        val data = load.load("https://www.youtube.com/youtubei/v1/player?prettyPrint=false", body.toString(), null,
                             mapOf("User-Agent" to client.agent, "X-YouTube-Client-Name" to client.number.toString(), "X-YouTube-Client-Version" to version)).data
        return elementOrNull(String(data)) as? JsonObject ?: throw ModelClient.Failure("YouTube 没有回应。")
    }

    companion object {
        private val CLIENTS = listOf(
            Client(5, "com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
                   "clientName" to "IOS", "clientVersion" to "21.26.4", "deviceMake" to "Apple", "deviceModel" to "iPhone16,2", "osName" to "iPhone", "osVersion" to "18.3.2.22D82"),
            Client(101, "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
                   "clientName" to "VISIONOS", "clientVersion" to "1.02", "deviceMake" to "Apple", "deviceModel" to "RealityDevice17,1", "osName" to "visionOS", "osVersion" to "26.5.23O471"),
            Client(28, "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
                   "clientName" to "ANDROID_VR", "clientVersion" to "1.65.10", "deviceMake" to "Oculus", "deviceModel" to "Quest 3", "androidSdkVersion" to "32", "osName" to "Android", "osVersion" to "12L"),
        )

        fun asksForSignIn(state: String?, reason: String): Boolean {
            val words = reason.lowercase()
            // A question about the age is about this video, not about this device.
            if ("your age" in words) return false
            return "not a bot" in words || "sign in to confirm" in words || state == "LOGIN_REQUIRED" && ("sign in" in words || "bot" in words)
        }

        /**
         * English or Chinese of the publisher, then the automatic ones, then whatever there is.
         * A dubbed video has automatic captions for every voice, and the first may be any language.
         */
        fun choose(tracks: List<Track>): Track? {
            fun preferred(tracks: List<Track>) = listOf("en", "zh-Hans", "zh-CN", "zh", "zh-Hant", "zh-TW").firstNotNullOfOrNull { name -> tracks.firstOrNull { it.language == name || it.language.startsWith("$name-") } }
            val (automatic, own) = tracks.partition { it.isAutomatic }
            return preferred(own) ?: preferred(automatic) ?: automatic.firstOrNull() ?: own.firstOrNull()
        }
    }
}
