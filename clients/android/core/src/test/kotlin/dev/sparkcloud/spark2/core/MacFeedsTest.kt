package dev.sparkcloud.spark2.core

import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The subscriptions of the phone and of the person's own Mac. Every address is made up. The cases are those of `MacFeedsTests.swift`. */
@OptIn(ExperimentalCoroutinesApi::class)
class MacFeedsTest {
    private val root = Files.createTempDirectory("mac-feeds").toFile()
    private val mac = FakeMac()

    @After fun clean() { root.deleteRecursively() }

    private fun TestScope.phone(): MobileSession {
        val here = StandardTestDispatcher(testScheduler)
        val saved = SavedDevice(ServiceMode.PERSONAL, ServiceRoute(listOf("https://synthetic.local:18764"), "0f".repeat(32)), "phone")
        val session = MobileSession(MemoryStore(), mac, backgroundScope, here, File(root, "Reading"),
                                    Standalone(LocalLibrary(File(root, "Local"), here) { NOW }, { throw PageReader.Offline() }, { _, _ -> throw PageReader.Offline() }, { PictureFitter.Answer.Missing }, { _, _, _ -> throw PageReader.Offline() }),
                                    MemoryStore(saved)) { NOW }
        session.openLibrary()
        return session
    }

    /** The files of the subscriptions are written on real threads, which the clock of the test does not wait for. A suspended test does. */
    private suspend fun sync(session: MobileSession) = session.mac!!.run()

    private suspend fun turnOn(session: MobileSession): MacSync {
        val sync = session.mac!!
        sync.setSyncsFeeds(true)
        sync(session)
        assertEquals(null, sync.state.value.feeds.problem)
        assertTrue(sync.state.value.feeds.isOn)
        return sync
    }

    private fun feed(vararg addresses: String) = MacShare.Feed(addresses.toList(), "合成来源", "信息", "组", false)
    private val MobileSession.feeds get() = subscriptions!!.state.value.feeds
    private val MobileSession.addresses get() = feeds.map { it.address }.sorted()

    /** As if it had been added on the phone before. */
    private fun subscribe(vararg feeds: Pair<String, String>) {
        val folder = File(root, "Local/Feeds").also { it.mkdirs() }
        for ((index, pair) in feeds.withIndex()) {
            val id = "00000000-0000-0000-0000-00000000000$index"
            File(folder, "$id.json").writeText("""{"id":"$id","title":"手机的","kind":"播客","address":"${pair.first}","feed":"${pair.second}","added":1,"start":5}""")
        }
    }

    @Test fun theMacSaysWhichSourcesAreNotCheckedOnTheirOwn() = runTest {
        val quiet = feed("https://a.example/feed").copy(manual = true)
        val automatic = feed("https://b.example/feed").copy(manual = false)
        val older = feed("https://c.example/feed")
        mac.feeds = mutableListOf(quiet, automatic, older)
        val session = phone()
        val sync = turnOn(session)
        fun manual(address: String) = session.feeds.first { it.address == address }.manual
        assertEquals(true to false, manual("https://a.example/feed") to manual("https://b.example/feed"))
        // A choice made here stays while the Mac says the same.
        val own = session.subscriptions!!
        val first = session.feeds.first { it.address == "https://a.example/feed" }
        own.change(first.id, first.title, first.kind, first.group, first.skipsShorts, manual = false)
        val third = session.feeds.first { it.address == "https://c.example/feed" }
        own.change(third.id, third.title, third.kind, third.group, third.skipsShorts, manual = true)
        sync(session)
        assertEquals(false, manual("https://a.example/feed"))
        // The first word of a Mac that did not say before leaves "by hand" chosen here, and a second row of a source does not undo the first.
        mac.feeds = mutableListOf(quiet, automatic.copy(manual = true), older.copy(manual = false), quiet.copy(manual = false))
        sync(session)
        assertEquals(false to true, manual("https://a.example/feed") to manual("https://b.example/feed"))
        assertEquals(true, manual("https://c.example/feed"))
    }

    @Test fun nothingIsAskedUntilThePersonWantsIt() = runTest {
        mac.feeds = mutableListOf(feed("https://a.example/feed"))
        subscribe("https://b.example/feed" to "https://b.example/feed")
        val session = phone()
        sync(session)
        assertTrue("feeds" !in mac.asked)
        session.subscriptions!!.open()
        assertEquals(listOf("https://b.example/feed"), session.addresses)
    }

    @Test fun anEmptyPhoneOrAListThatVanishedOnlyTakes() = runTest {
        mac.feeds = mutableListOf(feed("https://a.example/feed"), feed("https://b.example/feed"))
        val session = phone()
        val sync = turnOn(session)
        assertEquals(listOf("https://a.example/feed", "https://b.example/feed"), session.addresses)
        assertTrue(session.feeds.all { it.start == 0 && it.group == "组" })
        assertEquals(2 to 1, sync.state.value.feeds.let { it.shared to it.secretThere })
        // Only the list is lost.
        File(root, "Local/Feeds").deleteRecursively()
        val second = phone()
        sync(second)
        assertEquals(2, second.feeds.size)
        // The app is put on anew.
        File(root, "Local").deleteRecursively()
        val third = phone()
        turnOn(third)
        assertEquals(2, third.feeds.size)
        assertTrue(mac.feedChanges.isEmpty())
    }

    @Test fun bothListsAreJoinedAndWrittenDifferentlyIsTheSame() = runTest {
        mac.feeds = mutableListOf(feed("https://www.a.example/feed/"), feed("https://www.youtube.com/channel/UCaaaaaaaaaaaaaaaaaaaaaa"))
        subscribe("https://a.example/feed" to "https://a.example/feed", "https://www.youtube.com/@synthetic" to "https://www.youtube.com/feeds/videos.xml?channel_id=UCaaaaaaaaaaaaaaaaaaaaaa",
                  "https://b.example/" to "https://b.example/rss", "https://c.example/feed?token=synthetic" to "https://c.example/feed?token=synthetic")
        val session = phone()
        val sync = turnOn(session)
        assertEquals(4, session.feeds.size)
        assertEquals(listOf(listOf("https://b.example/rss", "https://b.example/")), mac.feedChanges.single().add.map { it.addresses })
        assertTrue(mac.feedChanges.single().remove.isEmpty())
        assertEquals(3 to 1, sync.state.value.feeds.let { it.shared to it.secretHere })
        sync(session)
        assertTrue(mac.feedChanges.single().add.single().skipsShorts)
        assertEquals(false, mac.feedChanges.single().add.single().shortsChosen)
        assertEquals(null, mac.feedChanges.single().shorts)
    }

    @Test fun thePodcastDefaultDoesNotOverrideTheMacOnFirstSync() = runTest {
        val address = "https://a.example/feed"
        subscribe(address to address)
        val session = phone()
        session.subscriptions!!.open()
        val source = session.feeds.single()
        assertEquals(null, source.shortsChoice)
        assertTrue(source.skipsShorts)
        mac.feeds = mutableListOf(feed(address).copy(kind = "播客", skipsShorts = false))

        turnOn(session)
        assertTrue(mac.feedChanges.isEmpty())
        assertEquals(false, mac.feeds!!.single().skipsShorts)
    }

    @Test fun defaultsAreNotChoicesAndOnlyAnOlderMacCanTurnOffAnAgreedSkipImplicitly() = runTest {
        val podcast = feed("https://a.example/feed").copy(kind = "播客", skipsShorts = true)
        val other = feed("https://b.example/feed").copy(skipsShorts = true)
        mac.feeds = mutableListOf(podcast, other.copy(shortsChosen = false))
        val session = phone()
        val link = turnOn(session)
        assertTrue(session.feeds.all { it.macShorts == null })
        assertTrue(link.contents.shorts.isEmpty())
        assertTrue(session.feeds.single { it.kind == "播客" }.skipsShorts)
        val id = session.feeds.single { it.kind == "信息" }.id

        mac.feeds = mutableListOf(podcast, other)
        sync(session)
        assertEquals(mapOf(id to true), link.contents.shorts)
        mac.feeds = mutableListOf(podcast, other.copy(skipsShorts = false, shortsChosen = false))
        sync(session)
        assertEquals(true, session.feeds.single { it.id == id }.macShorts)
        assertEquals(true, link.contents.shorts[id])
        mac.feeds = mutableListOf(podcast, other.copy(skipsShorts = false))
        sync(session)
        assertEquals(false, session.feeds.single { it.id == id }.macShorts)
        assertEquals(false, link.contents.shorts[id])
        assertTrue(mac.feedChanges.isEmpty())
    }

    @Test fun aFirstConflictFavoursSkippingOnEitherSide() = runTest {
        val a = "https://a.example/feed"
        val b = "https://b.example/feed"
        subscribe(a to a, b to b)
        val session = phone()
        val own = session.subscriptions!!
        own.open()
        val second = session.feeds.single { it.address == b }
        own.change(second.id, second.title, "信息", second.group)
        for (source in session.feeds) own.change(source.id, source.title, source.kind, source.group, source.address == b)
        mac.feeds = mutableListOf(feed(a).copy(skipsShorts = true, shortsChosen = true), feed(b).copy(shortsChosen = true))
        turnOn(session)
        assertEquals(listOf(MacShare.FeedChange.Shorts(listOf(FeedKey.of(b)), true)), mac.feedChanges.single().shorts)
        assertTrue(session.feeds.all { it.skipsShorts })
        sync(session)
        assertEquals(1, mac.feedChanges.size)
    }

    @Test fun addingAFeedIncludesAnExplicitOffEvenAfterFollowingTheMac() = runTest {
        val address = "https://a.example/feed"
        subscribe(address to address)
        mac.feeds = mutableListOf()
        val session = phone()
        val own = session.subscriptions!!
        own.open()
        val source = session.feeds.single()
        own.change(source.id, source.title, source.kind, source.group, false)
        val link = turnOn(session)
        assertEquals(false, session.feeds.single().macShorts)
        link.setSyncsFeeds(false)
        mac.feeds = mutableListOf()
        turnOn(session)
        assertEquals(2, mac.feedChanges.size)
        for (change in mac.feedChanges) {
            assertEquals(true, change.add.single().shortsChosen)
            assertEquals(false, change.add.single().skipsShorts)
            assertEquals(null, change.shorts)
        }
    }

    @Test fun anExplicitOffIsSentAgainToAnotherMacUsingThePodcastDefault() = runTest {
        val address = "https://a.example/feed"
        subscribe(address to address)
        val session = phone()
        val own = session.subscriptions!!
        own.open()
        val source = session.feeds.single()
        own.change(source.id, source.title, source.kind, source.group, false)
        val row = feed(address).copy(kind = "播客", skipsShorts = true, shortsChosen = false)
        mac.feeds = mutableListOf(row)
        turnOn(session).setSyncsFeeds(false)
        mac.feeds = mutableListOf(row)
        turnOn(session)
        val off = MacShare.FeedChange.Shorts(listOf(FeedKey.of(address)), false)
        assertEquals(listOf(listOf(off), listOf(off)), mac.feedChanges.map { it.shorts })
    }

    @Test fun restartingSyncDoesNotSendBackThePreviousMacChoice() = runTest {
        val row = feed("https://a.example/feed").copy(kind = "播客", shortsChosen = true)
        mac.feeds = mutableListOf(row)
        val session = phone()
        val sync = turnOn(session)
        assertEquals(false, session.feeds.single().macShorts)
        mac.feeds = mutableListOf(row.copy(skipsShorts = true))
        sync(session)
        assertEquals(true, session.feeds.single().macShorts)
        sync.setSyncsFeeds(false)
        mac.feeds = mutableListOf(row)
        val reopened = phone()
        turnOn(reopened)
        assertTrue(mac.feedChanges.isEmpty())
        assertEquals(false, reopened.feeds.single().skipsShorts)
    }

    @Test fun anExplicitOffWinsTheFirstMeetingAndLaterChangesGoBothWays() = runTest {
        val address = "https://a.example/feed"
        subscribe(address to address)
        val session = phone()
        val own = session.subscriptions!!
        own.open()
        val source = session.feeds.single()
        own.change(source.id, source.title, source.kind, source.group, false)
        val row = feed(address).copy(kind = "播客", skipsShorts = true)
        mac.feeds = mutableListOf(row)
        turnOn(session)
        val choice = MacShare.FeedChange.Shorts(listOf(FeedKey.of(address)), false)
        assertEquals(listOf(choice), mac.feedChanges.single().shorts)
        assertEquals(false, mac.feeds!!.single().skipsShorts)
        assertEquals(false, session.feeds.single().skipsShorts)

        mac.feeds = mutableListOf(row.copy(shortsChosen = true))
        val reopened = phone()
        sync(reopened)
        assertEquals(null, reopened.feeds.single().shortsChoice)
        assertEquals(true, reopened.feeds.single().macShorts)
        reopened.subscriptions!!.change(source.id, source.title, source.kind, source.group, false)
        sync(reopened)
        assertEquals(false, mac.feeds!!.single().skipsShorts)
        sync(reopened)
        assertEquals(2, mac.feedChanges.size)
    }

    @Test fun aSourceThatIsNotUpdatedHereIsNotHandedToTheMac() = runTest {
        mac.feeds = mutableListOf()
        subscribe("https://a.example/feed" to "https://a.example/feed")
        val session = phone()
        val own = session.subscriptions!!
        own.open()
        val feed = session.feeds.single()
        own.change(feed.id, feed.title, feed.kind, feed.group, feed.skipsShorts, paused = true)
        turnOn(session)
        sync(session)
        assertTrue(mac.feedChanges.all { it.add.isEmpty() })
        own.change(feed.id, feed.title, feed.kind, feed.group, feed.skipsShorts, paused = false)
        sync(session)
        assertEquals(feed.address, mac.feedChanges.single().add.single().addresses.first())
    }

    @Test fun leavingGoesBothWaysAndOnlyByName() = runTest {
        mac.feeds = listOf("a", "b", "c").map { feed("https://$it.example/feed") }.toMutableList()
        val session = phone()
        turnOn(session)
        session.subscriptions!!.remove(session.feeds.first { "a.example" in it.address }.id)
        // One was left on the Mac, and one is only missing there.
        mac.feeds!!.removeAll { "a.example" !in it.addresses[0] }
        mac.feedsGone += "https://b.example/feed"
        sync(session)
        assertEquals(listOf("https://c.example/feed"), session.addresses)
        assertTrue(mac.feeds!!.isEmpty())
        assertEquals(listOf(listOf(listOf("https://a.example/feed"))), mac.feedChanges.map { it.remove })
        sync(session)
        assertEquals(1, mac.feedChanges.size)
    }

    @Test fun oneThatTheMacDoesNotTakeStaysHere() = runTest {
        mac.feeds = mutableListOf()
        mac.refusesFeeds = true
        mac.feedsGone += "https://a.example/feed"
        subscribe("https://a.example/feed" to "https://a.example/feed")
        val session = phone()
        val sync = turnOn(session)
        repeat(2) { sync(session) }
        assertEquals(listOf("https://a.example/feed"), session.addresses)
        assertEquals(1, mac.feedChanges.size)
        assertEquals(0, sync.state.value.feeds.shared)
    }

    @Test fun leavingNamesItAsTheMacDoes() = runTest {
        mac.feeds = mutableListOf(feed("https://a.example/feed?q='x'"))
        val session = phone()
        turnOn(session)
        session.subscriptions!!.remove(session.feeds[0].id)
        sync(session)
        assertEquals(listOf(listOf("https://a.example/feed?q='x'")), mac.feedChanges.single().remove)
        assertTrue(session.feeds.isEmpty())
    }

    @Test fun turnedOffBothSidesKeepWhatTheyHave() = runTest {
        mac.feeds = mutableListOf(feed("https://a.example/feed"), feed("https://b.example/feed"))
        val session = phone()
        turnOn(session).setSyncsFeeds(false)
        session.subscriptions!!.remove(session.feeds[0].id)
        mac.feeds!!.clear()
        mac.feedsGone += "https://b.example/feed"
        sync(session)
        assertEquals(1, session.feeds.size)
        assertTrue(mac.feedChanges.isEmpty())
    }

    @Test fun anotherLibraryIsNotMixedInWithoutAQuestion() = runTest {
        mac.feeds = mutableListOf(feed("https://a.example/feed"))
        val session = phone()
        val sync = turnOn(session)
        mac.library = "two"
        mac.feeds!!.clear()
        sync(session)
        assertTrue(!sync.state.value.feeds.isOn && sync.state.value.feeds.problem != null)
        assertEquals(1, session.feeds.size)
        assertTrue(mac.feedChanges.isEmpty())
    }

    @Test fun anOlderMacIsNamedAndTheRestGoesOn() = runTest {
        val session = phone()
        session.mac!!.setSyncsFeeds(true)
        sync(session)
        assertNotNull(session.mac!!.state.value.feeds.problem)
        assertEquals(null, session.mac!!.state.value.problem)
        assertTrue("research" in mac.asked)
    }

    @Test fun anArticleThatBothCollectedIsThereOnce() = runTest {
        mac.feeds = mutableListOf(feed("https://a.example/feed"))
        val session = phone()
        turnOn(session)
        val library = session.library!!
        val store = session.openLibrary()!!.store
        val ids = listOf("one", "two", "three", "four").map { name ->
            library.take(FeedItem(name, "https://a.example/$name", "正文。".repeat(400), published = 1_790_000_000), session.feeds[0], NOW)!!
        }
        fun key(id: String) = ShelfItem.Key(ResourceKind.DOC, id)
        store.change(key(ids[0])) { it.copy(read = LocalFlag(true), section = ReadingSection.BODY, part = 0.5f) }
        store.change(key(ids[1])) { it.copy(reflection = "想法") }
        for (name in listOf("one", "two")) mac.articles["mac-$name"] = FakeMac.Article("Mac 的正文。", name, link = "https://a.example/$name")
        // A feed with one link for everything: on the same day it brought something else.
        mac.articles["mac-four"] = FakeMac.Article("Mac 的正文。", "另一期", link = "https://a.example/four")
        sync(session)
        // What the person worked on stays, and so does what the Mac does not have.
        assertEquals(listOf(true, false, false, false), ids.map { library.entry(it)!!.archived })
        assertEquals(true, store.record(key("mac-one")).read?.value)
        // The Mac knows the day only.
        val day = java.time.Instant.ofEpochSecond(1_790_000_000).atZone(java.time.ZoneId.systemDefault()).toLocalDate()
        fun there(published: Long) = MacShare.Article("mac-three", "t", "three", "剪藏", "", "", "Mac 的正文。", created = NOW, updated = NOW, published = published, link = "https://a.example/three")
        assertEquals(listOf(ids[2], null, null), listOf(day, day.minusDays(1)).map { library.twin(there(it.atStartOfDay(java.time.ZoneId.systemDefault()).toEpochSecond()))?.id } + library.twin(there(1_790_000_060))?.id)
        assertEquals(ReadingSection.BODY to 0.5f, store.record(key("mac-one")).let { it.section to it.part })
    }

    @Test fun addressesAreCompared() {
        for ((one, other, isSame) in listOf(Triple("https://WWW.a.example/feed/", "http://a.example/feed", true), Triple("https://a.example/feed?x=1", "https://a.example/feed", false), Triple("https://a.example/A", "https://a.example/a", false),
                                            Triple("https://m.youtube.com/playlist?list=PL12345", "https://www.youtube.com/feeds/videos.xml?playlist_id=PL12345", true))) assertEquals(isSame, FeedKey.of(one) == FeedKey.of(other))
        for ((address, isKey) in listOf("https://a.example/private/x.rss" to true, "https://a.example/feed?auth=x" to true, "https://a.example/${"a1".repeat(16)}.xml" to true, "https://a.example/feed" to false,
                                        "https://www.youtube.com/feeds/videos.xml?key=x" to false)) assertEquals(address, isKey, PrivateAddress.looks(address))
    }
}
