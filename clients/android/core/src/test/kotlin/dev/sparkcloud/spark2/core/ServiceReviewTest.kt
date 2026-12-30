package dev.sparkcloud.spark2.core

import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test

class ServiceReviewTest {
    private fun client(vararg replies: String): ReadingClient {
        val answers = replies.iterator()
        return ReadingClient(ServiceRoute(listOf("https://synthetic.local:18764")), "fake", Transport { Transport.Reply(200, answers.next()) })
    }
    private val first = """{"id":"a","rev":3,"previous":"b","sources":[{"state":"unavailable"}],"next":1}"""
    @Test fun reportsKeepTheirOrderAndPreviousEdition() = runTest {
        val all = client(first, """{"id":"a","rev":3,"sources":[{"state":"current","id":"x","kind":"doc"}]}""").history("a")
        assertEquals("b", all.previous)
        assertEquals(listOf(false, true), all.sources.map { it.readable })
    }
    @Test fun changedReportAndLoopingCursorAreRefused() = runTest {
        for (other in listOf(first, first.replace(":3", ":4"))) {
            try { client(first, other).history("a"); fail() } catch (_: ReadingProblem) {}
        }
    }
    @Test fun sessionsContinuePastAnEmptyPageAndRejectBadSourceIndices() = runTest {
        val list = client("""{"items":[],"next":"2"}""", """{"items":[{"target":{"kind":"session","id":"abc"},"confirmedAt":10,"title":"标题"}]}""")
        assertEquals("abc", list.discussions().single().target.id)
        val reply = """{"version":1,"sources":[],"content":{"title":"讨论","messages":[{"role":"user","text":"问题","sourceIndices":[0]}]}}"""
        try { client(reply).discussion("abc"); fail() } catch (_: ReadingProblem) {}
    }
}
