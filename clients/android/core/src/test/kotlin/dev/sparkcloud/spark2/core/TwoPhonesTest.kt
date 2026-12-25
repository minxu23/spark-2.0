package dev.sparkcloud.spark2.core

import java.io.File
import java.nio.file.Files
import kotlin.random.Random
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Two phones and a service change the same articles in any order, while answers get lost and Spark is started again. `SPARK_SEEDS` asks for more than the usual few. */
@OptIn(ExperimentalCoroutinesApi::class)
class TwoPhonesTest {
    private val root: File = Files.createTempDirectory("phones").toFile()

    @After fun clean() { root.deleteRecursively() }

    private class Phone(val session: MobileSession) {
        val library get() = session.library!!
        val local get() = session.openLibrary()!!
        val sync get() = session.librarySync.value!!
        suspend fun bodies() = library.all().map { library.whole(it.id)!!.body }
        suspend fun live() = library.all().filter { !it.archived }
    }

    private fun TestScope.phone(service: SyncedService, folder: File): Phone {
        val here = StandardTestDispatcher(testScheduler)
        val session = MobileSession(MemoryStore(), service, backgroundScope, here, File(folder, "Reading"),
            Standalone(LocalLibrary(File(folder, "Local"), here) { NOW }, { throw PageReader.Offline() }, { _, _ -> throw PageReader.Offline() },
                       { PictureFitter.Answer.Missing }, { _, _, _ -> throw PageReader.Offline() })) { NOW + testScheduler.currentTime / 1000 }
        session.open(FakeService.link())
        session.confirmPairing("合成手机", false)
        until("connected") { session.connection.value != null }
        return Phone(session)
    }

    @Test fun nothingWrittenIsLostAndBothAgree() = runTest(timeout = kotlin.time.Duration.parse("30m")) {
        for (seed in 0 until (System.getenv("SPARK_SEEDS")?.toInt() ?: 25)) {
            val random = Random(seed)
            val service = SyncedService()
            val folders = listOf(File(root, "$seed-a"), File(root, "$seed-b"))
            val phones = folders.map { phone(service, it) }.toMutableList()
            phones.forEach { it.sync.turn(true); runCurrent() }
            // Every word is written once, and an edit only adds to the text that it saw.
            val words = mutableListOf<String>()
            val thoughts = mutableListOf<String>()
            fun word(sign: String) = "$sign${words.size + thoughts.size}。"
            repeat(30) {
                val number = random.nextInt(2)
                val phone = phones[number]
                val one = phone.live().randomOrNull(random)
                when (random.nextInt(11)) {
                    0 -> word("新").let { words += it; phone.library.collect(Clip("篇" + words.size, text = it)) }
                    1, 2 -> if (one != null) word("改").let { words += it; phone.library.save(one.id, one.rev, one.title, phone.library.whole(one.id)!!.body + "\n\n" + it) }
                    3 -> if (one != null) word("想").let { thoughts += it; phone.local.page(item(one.id)).also { page -> page.open(); page.setReflection(page.state.value.record.reflection + it) } }
                    4 -> if (one != null) phone.library.setArchived(one.id, true)
                    5 -> phone.library.all().filter { it.archived }.randomOrNull(random)?.let { phone.library.setArchived(it.id, false) }
                    6 -> service.articles.values.filter { !it.archived }.randomOrNull(random)?.let { there -> word("网").let { words += it; there.rewrite(there.body + "\n\n" + it) } }
                    7 -> service.articles.values.randomOrNull(random)?.let { it.archived = !it.archived; it.rev += 1; it.shared = false }
                    8 -> { service.losing += listOf("put", "read", "restore", "archive", "personal_patch", "versions").random(random); service.breaksOff = random.nextBoolean() }
                    9 -> { service.away = false; phone.sync.run(whole = random.nextBoolean()) }
                    10 -> {
                        // Spark is ended without a word, and starts from what lies on the disk.
                        val copy = File(root, "$seed-$it")
                        folders[number].takeIf { file -> file.exists() }?.let { from -> phone.session.flush(); from.copyRecursively(copy) }
                        phone.session.disconnect().join()
                        folders[number].deleteRecursively()
                        copy.copyRecursively(folders[number])
                        service.away = false
                        phones[number] = phone(service, folders[number])
                    }
                }
                advanceTimeBy(random.nextLong(8_000)); runCurrent()
            }
            service.losing.clear(); service.away = false
            repeat(5) { phones.forEach { it.sync.run(whole = true); advanceTimeBy(60_000); runCurrent() } }
            val said = "seed $seed: " + phones.map { it.sync.state.value.problem }
            val everywhere = phones.flatMap { it.bodies() } + service.articles.values.map { it.body }
            for (word in words) assertTrue("$said lost $word of $words in $everywhere", everywhere.any { word in it })
            val there = service.articles.filter { !it.value.archived }.values.map { it.body }.sorted()
            for (phone in phones) assertEquals(said, there, phone.live().map { phone.library.whole(it.id)!!.body }.sorted())
            phones.forEach { it.session.disconnect().join() }
        }
    }
}
