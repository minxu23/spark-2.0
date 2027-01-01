package dev.sparkcloud.spark2.core

import java.io.File
import kotlinx.serialization.Serializable
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

internal class ResearchTaskTest {
    @Serializable class Contract(
        val kinds: List<String>, val places: List<String>, val states: List<String>, val refusals: List<String>,
        val task: ResearchTask, val progress: ResearchProgress, val cases: List<Case>,
    )
    @Serializable class Case(
        val name: String, val refusal: ResearchTask.Refusal?, val member: String = "m", val space: String = "s",
        val missing: Boolean = false, val revision: String = "r1", val health: ResearchTask.Health = ResearchTask.Health.normal,
        val permission: ResearchTask.Permission = ResearchTask.Permission.cloudModel, val place: ResearchTask.Place? = null,
        val consent: Boolean = true, val usesCloudModel: Boolean = true, val now: Long = 1000,
    )

    @Test fun contract() {
        val file = File(System.getProperty("spark.samples")!!).resolveSibling("research-task.json")
        val contract = json.decodeFromString<Contract>(file.readText())
        assertEquals(contract.kinds, ResearchTask.Kind.entries.map { it.name })
        assertEquals(contract.places, ResearchTask.Place.entries.map { it.name })
        assertEquals(contract.states, ResearchProgress.State.entries.map { it.name })
        assertEquals(contract.refusals, ResearchTask.Refusal.entries.map { it.name })
        val task = contract.task
        for (case in contract.cases) {
            val asked = task.copy(place = case.place ?: task.place, consent = task.consent.takeIf { case.consent })
            val library = if (case.missing) emptyMap() else mapOf("a" to ResearchTask.Material(case.revision, case.permission, case.health))
            assertEquals(case.name, case.refusal, asked.refusal(case.space, case.member, library, case.usesCloudModel, case.now))
        }
        val progress = contract.progress
        assertEquals(task.id, progress.task)
        assertTrue(progress.follows(null))
        assertFalse(progress.follows(progress))
        assertFalse(progress.follows(progress.copy(number = 3)))
        assertFalse(progress.follows(progress.copy(task = "other", number = 1)))
        val finished = progress.copy(number = 3, state = ResearchProgress.State.finished)
        assertTrue(finished.follows(progress))
        assertFalse(progress.copy(number = 4).follows(finished))
    }
}
