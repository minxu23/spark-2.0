package dev.sparkcloud.spark2.core

import java.io.File
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.Serializable
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

internal class NoteworthyTest {
    @get:Rule val folder = TemporaryFolder()

    @Serializable class Cases(val follows: Set<String>, val cases: List<Case>)
    @Serializable class Case(val name: String, val arrive: List<Arrival>, val shown: List<String>)
    @Serializable class Arrival(
        val id: String, val kind: Noteworthy.Change = Noteworthy.Change.added, val title: String = "",
        val revision: String = "", val origin: String? = null, val topics: Set<String> = emptySet(),
    )

    @Test fun contract() {
        val file = File(System.getProperty("spark.samples")!!).resolveSibling("noteworthy.json")
        val cases = json.decodeFromString<Cases>(file.readText())
        for (case in cases.cases) {
            val state = Noteworthy()
            case.arrive.forEachIndexed { index, a ->
                state.take(a.kind, a.id, 100L - index, a.title, a.revision, a.origin, a.topics)
            }
            assertEquals(case.name, case.shown, state.due(100, cases.follows).map { "${it.material} ${it.reason}" })
            assertTrue(case.name, state.due(100, emptySet()).isEmpty())
        }
    }

    @Test fun phoneOnlyPointsOutNewMaterialOnce() = runBlocking {
        val library = LocalLibrary(folder.root)
        val names = setOf("合成乙", "合成丙")
        val now = 1790000000L
        suspend fun put(id: String, text: String, days: Int = 0, link: String? = null, category: String = "剪藏") {
            library.make(LocalLibrary.Entry(id = id, title = id, rev = 1, created = now, updated = now - days * 86400L,
                category = category, link = link), text)
        }
        put("起点", "合成乙已有")
        val watch = library.watch
        watch.check(names, now)
        assertTrue(watch.state.value.rows.isEmpty())
        put("旧文", "合成乙旧文", 8)
        put("笔记", "合成乙记录", category = "随手记")
        put("新增", "合成乙和合成丙", 7, "https://synthetic.invalid/a?utm_source=x")
        watch.check(names, now)
        assertNull(watch.state.value.problem)
        val row = watch.state.value.rows.single()
        assertEquals("新增", row.title)
        assertEquals("关注的「合成丙」有新资料", row.words)
        watch.decide(row, now + 60)
        val again = PhoneWatch(library)
        again.check(names, now + 59)
        assertTrue(again.state.value.rows.isEmpty())
        again.check(names, now + 60)
        again.decide(again.state.value.rows.single())
        put("同源", "合成乙另一版", link = "https://synthetic.invalid/a")
        put("转载", "合成乙和合成丙")
        put("更正", "合成乙修订", link = "https://synthetic.invalid/a")
        val reopened = PhoneWatch(library)
        reopened.check(names, now + 61)
        assertEquals("关注的「合成乙」有更正", reopened.state.value.rows.single().words)
        library.setArchived("更正", true)
        reopened.check(names, now + 62)
        assertTrue(reopened.state.value.rows.isEmpty())
        library.setArchived("更正", false)
        reopened.check(names, now + 63)
        assertTrue(reopened.state.value.rows.isEmpty())
        assertNull(reopened.state.value.problem)
    }

    @Test fun withdrawalCancelsPostponement() {
        val state = Noteworthy()
        val names = setOf("合成甲")
        state.take(Noteworthy.Change.added, "a", 1, "甲", "r1", topics = names)
        state.decide(state.due(1, names).single().id, 10)
        state.take(Noteworthy.Change.withdrawn, "a", 2)
        assertTrue(state.due(10, names).isEmpty())
    }
}
