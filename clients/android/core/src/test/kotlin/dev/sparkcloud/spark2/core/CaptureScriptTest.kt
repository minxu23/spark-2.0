package dev.sparkcloud.spark2.core

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The phone reads web pages with the scripts of the Apple clients. Keep shared logic identical except for Android’s three capture safeguards. */
class CaptureScriptTest {
    private fun root(): File = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "clients/apple").isDirectory }

    @Test fun scriptsMatchExceptAndroidSafeguards() {
        val swift = File(root(), "clients/apple/Shared/Sources/SparkCapture/WebCapture.swift").readText()
        for (name in listOf("article", "extract")) {
            val found = Regex("private static let $name = #\"\"\"\n(.*?)\n( *)\"\"\"#", RegexOption.DOT_MATCHES_ALL).find(swift)!!
            val text = found.groupValues[1].lines().joinToString("\n") { it.removePrefix(found.groupValues[2]) }
            val android = File(root(), "clients/android/app/src/main/res/raw/$name.js").readText().removeSuffix("\n")
            assertEquals(name, text, if (name == "extract") sharedExtraction(android) else android)
        }
    }

    // Require each Android safeguard exactly once before comparing the rest with Apple.
    private fun sharedExtraction(script: String): String {
        fun String.shared(android: String, apple: String): String {
            val start = indexOf(android)
            assertTrue("Missing or repeated Android rule: $android", start >= 0 && start == lastIndexOf(android))
            return replaceFirst(android, apple)
        }
        return script.shared("  const d = visibleCopy(document.body)\n  if (!d) return []", "  const d = document.body.cloneNode(true)")
            .shared("    if (!s || !s.trim() || !publicLink(s)) return ''", "    if (!s || !s.trim()) return ''")
            .shared("      if(t==='IMG')return '〔图片未保存〕'", "      if(t==='IMG')return ''")
    }
}
