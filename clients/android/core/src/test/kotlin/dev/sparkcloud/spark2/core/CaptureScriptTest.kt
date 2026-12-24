package dev.sparkcloud.spark2.core

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Test

/** The phone reads web pages with the scripts of the Apple clients. A change there must come here too. */
class CaptureScriptTest {
    private fun root(): File = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "clients/apple").isDirectory }

    @Test fun scriptsAreTheSame() {
        val swift = File(root(), "clients/apple/Shared/Sources/SparkCapture/WebCapture.swift").readText()
        for (name in listOf("article", "extract")) {
            val found = Regex("private static let $name = #\"\"\"\n(.*?)\n( *)\"\"\"#", RegexOption.DOT_MATCHES_ALL).find(swift)!!
            val text = found.groupValues[1].lines().joinToString("\n") { it.removePrefix(found.groupValues[2]) }
            assertEquals(name, text, File(root(), "clients/android/app/src/main/res/raw/$name.js").readText().removeSuffix("\n"))
        }
    }
}
