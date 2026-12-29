package dev.sparkcloud.spark2.core

import kotlinx.coroutines.test.*
import org.junit.Assert.*
import org.junit.Test

class ServiceTasksTest {
    private class Fixture(scope: TestScope, role: String = "member") {
        var model = "one"
        var lose = false
        var phase = "failed"
        val sent = mutableListOf<String>()
        var duplicate = false
        val transport = Transport { message ->
            val op = message.url.substringAfterLast('/')
            val body = when (op) {
                "jobs" -> {
                    val job = """{"id":"j","state":"$phase","created":42,"stage":"collect","execution":{"actions":["retry","pause","cancel","resume","reader"],"waitReason":""}}"""
                    """{"items":[$job${if (duplicate) ",$job" else ""}]}"""
                }
                "capabilities" -> """{"version":1,"workspace":"workspace","member":"m","service":"team","role":"$role","paired":true,"taskExecution":true,"episodeTerms":{"paidModel":true,"model":"$model","payer":"member"}}"""
                else -> {
                    sent.add(op + message.body)
                    phase = when (op) { "cancel" -> "done"; "pause" -> "paused"; else -> "queued" }
                    if (lose) throw ReadingProblem(ReadingProblem.Kind.LOST)
                    """{"id":"j","state":"$phase"}"""
                }
            }
            Transport.Reply(200, body)
        }
        val dispatcher = StandardTestDispatcher(scope.testScheduler)
        val session = MobileSession(MemoryStore(), transport, scope.backgroundScope, dispatcher) { NOW }
        val tasks = Connection(ReadingClient(ServiceRoute(listOf("https://synthetic.local:18764","https://second.local:18764")), "fake", transport),
            "fake", Capabilities(1,"workspace","team","m",role,true,taskExecution=true), ServiceMode.TEAM,NOW+10000, session,
            ReadingStore(null, ReadingStore.Identity("team","workspace","m"), scope.backgroundScope,dispatcher)).tasks
        val row get() = tasks.list.state.value.value!!.single()
    }

    @Test fun changedTermsAndLostResponse() = runTest {
        val f = Fixture(this)
        f.tasks.list.load()
        fun retry(confirmed: Boolean) {
            val offer = if (confirmed) f.tasks.state.value.offer!! else null
            repeat(2) { f.tasks.request(f.row, JobAction.RETRY, offer) }
            until { !f.tasks.state.value.working }
        }
        retry(false)
        f.model = "two"
        retry(true)
        assertTrue(f.sent.isEmpty())
        retry(false)
        f.lose = true
        retry(true)
        assertTrue(f.sent.single().contains("two"))
        assertEquals("queued", f.row.state)
        assertNotNull(f.tasks.state.value.problem)
    }

    @Test fun unadvertisedActionsAndUnexpectedStageAreBlocked() {
        val actions = ServiceJob.Execution("", listOf("reader", "pause"))
        val job = ServiceJob("j", "running", "summarize", 1, execution = actions)
        assertTrue(job.actions().isEmpty())
        assertFalse(job.readable)
        assertTrue(job.copy(state = "failed", canSummarize = true).actions().isEmpty())
        assertEquals(listOf(JobAction.RETRY), job.copy(state = "done", canSummarize = true).actions())
    }

    @Test fun permissionAndInvalidList() = runTest {
        assertFalse(Fixture(this, "guest").tasks.available)
        val f = Fixture(this)
        f.duplicate = true
        f.tasks.list.load()
        assertNotNull(f.tasks.list.state.value.problem)
    }

    @Test fun controlsFollowCurrentPhase() = runTest {
        val f = Fixture(this)
        f.phase = "queued"
        f.tasks.list.load()
        val stale = f.row
        for (action in listOf(JobAction.PAUSE, JobAction.RESUME, JobAction.CANCEL)) {
            f.tasks.request(f.row, action)
            until { !f.tasks.state.value.working }
        }
        assertTrue(f.row.readable)
        assertNotNull(f.tasks.state.value.problem)
        f.tasks.request(stale, JobAction.PAUSE)
        assertEquals(3, f.sent.size)
        assertTrue(f.row.actions().isEmpty())
    }
}
