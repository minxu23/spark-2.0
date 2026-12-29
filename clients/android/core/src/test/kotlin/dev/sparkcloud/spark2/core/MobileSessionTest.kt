package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.MobileSession.Pairing
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class MobileSessionTest {
    private val service = FakeService()
    private val store = MemoryStore()

    @Test fun cachedRenameKeepsShelfTimeAndIgnoresAnOlderRevision() = runTest {
        val connection = connect(service).connection.value!!
        val row = item("article").copy(rev = 4, updated = 100, summary = "已有摘要", shared = true)
        connection.remember(listOf(row), NOW)

        connection.renamed(row.key, "新标题", 5)
        val renamed = row.copy(title = "新标题", rev = 5, shared = false)
        assertEquals(renamed, connection.listed(row))

        connection.renamed(row.key, "旧标题", 4)
        assertEquals(renamed, connection.listed(row))
    }

    @Test fun openingALinkContactsNobodyUntilConfirmed() = runTest {
        val session = makeSession(service)
        session.open(FakeService.link())
        assertEquals(ServiceMode.TEAM, (session.pairing.value as Pairing.Confirm).link.service)
        runCurrent()
        session.cancelPairing()
        runCurrent()
        assertNull(session.pairing.value)
        assertTrue(service.calls.isEmpty())
    }

    @Test fun nothingIsReadableBeforeThePageAllowsIt() = runTest {
        val session = makeSession(service, store)
        session.pair(remember = true, label = "  ")
        until { session.isWaiting }
        assertEquals("4821", (session.pairing.value as Pairing.Waiting).status.digits)
        assertTrue(session.connection.value == null && store.device != null)
        // Another link must not throw the waiting one away.
        session.open(FakeService.link(host = "other.local"))
        assertTrue(session.isWaiting)
        assertFalse("capabilities" in service.operations)
        service.state = "allowed"
        until { session.connection.value != null }
        assertTrue(session.pairing.value == null && session.remembers.value && session.notice.value == null)
        assertEquals("手机", service.calls.first().body["label"]?.jsonPrimitive?.content)
        assertEquals(FakeService.CODE, service.calls.first().bearer)
        assertFalse(service.calls.drop(1).any { it.bearer == FakeService.CODE })
    }

    @Test fun refusalsLeaveNothingBehind() {
        for ((kind, words) in listOf("denied" to "被拒绝", "revoked" to "已失效", "expired" to "超过五分钟")) runTest {
            val service = FakeService()
            val store = MemoryStore()
            if (kind == "expired") service.wait = -60
            val session = makeSession(service, store)
            session.pair(remember = true)
            until { session.isWaiting }
            if (kind == "denied") service.state = "denied" else service.revoked += service.known
            until { session.failure != null }
            assertTrue(session.failure!!, words in session.failure!!)
            assertTrue(store.device == null && session.connection.value == null && !session.remembers.value)
        }
    }

    @Test fun usedAndExpiredCodesReadDifferently() {
        for ((reason, words) in listOf("pairing_used" to "已被使用", "invalid_pairing" to "已过期")) runTest {
            val session = makeSession(FakeService().apply { redeemError = reason })
            session.pair()
            until { session.failure?.contains(words) == true }
        }
    }

    @Test fun lostReplyIsRetriedWithTheSameCredential() = runTest {
        service.loseRedeem = true
        val session = makeSession(service)
        session.pair()
        until { session.pairing.value is Pairing.Uncertain }
        service.down = false
        session.confirmPairing("合成手机", false)
        until { session.isWaiting }
        assertEquals(1, service.known.size)
    }

    @Test fun cancellingWithdrawsTheRequest() = runTest {
        val session = makeSession(service, store)
        session.pair(remember = true)
        until { session.isWaiting }
        session.cancelPairing()
        assertTrue(session.pairing.value == null && store.device == null)
        until { service.revoked == service.known }
    }

    @Test fun cancellingBeforeTheReplyWithdrawsToo() = runTest {
        service.slowRedeem = true
        val session = makeSession(service)
        session.pair()
        until { service.known.isNotEmpty() }
        session.cancelPairing()
        until { service.revoked == service.known }
    }

    @Test fun anAnswerGivenWhileThePhoneWasLockedCounts() = runTest {
        service.wait = -60
        val session = makeSession(service)
        session.pair()
        until { session.isWaiting }
        service.state = "allowed"
        until { session.connection.value != null }
    }

    @Test fun aFailedPairingGoesBackToTheSavedDevice() = runTest {
        connect(service, store, remember = true)
        val saved = store.device
        service.down = true
        val session = makeSession(service, store)
        session.restore()
        until { session.restoreProblem.value != null }
        service.down = false
        service.redeemError = "invalid_pairing"
        session.pair(remember = true)
        until { session.connection.value != null && !session.restoring.value }
        assertEquals(saved, store.device)
        assertNotNull(session.failure)
    }

    @Test fun closingTheAppDuringAPairingKeepsTheEarlierDevice() = runTest {
        val first = connect(service, store, remember = true)
        val saved = store.device!!
        service.state = "waiting"
        first.pair(remember = true)
        until { first.isWaiting }
        val kept = store.device!!
        assertNotEquals(saved.token, kept.token)
        // The app ends here. The new request is refused before it starts again.
        service.state = "allowed"
        service.revoked += kept.token
        val again = MemoryStore(kept)
        val session = makeSession(service, again)
        session.restore()
        until { session.connection.value != null }
        assertEquals(saved, again.device)
        assertEquals(saved.token, session.connection.value!!.token)
    }

    @Test fun aRefusalAfterARestartRestoresTheEarlierDevice() = runTest {
        connect(service, store, remember = true)
        val saved = store.device!!
        val next = "n".repeat(43)
        service.known += next
        service.waitingOnly = next
        store.save(SavedDevice(saved.service, saved.route, next, earlier = saved))
        val session = makeSession(service, store)
        session.restore()
        until { session.isWaiting }
        service.revoked += next
        until { session.connection.value?.token == saved.token }
        assertEquals(saved, store.device)
        assertNotNull(session.failure)
    }

    @Test fun aClosedAccountEndsTheSession() {
        for (reason in listOf("account_pending", "account_frozen")) runTest {
            val service = FakeService()
            val session = connect(service)
            // As the service does it: reading names the reason, and the credential itself is refused.
            service.closed = reason
            session.connection.value!!.shelf.reload()
            assertTrue(session.connection.value == null && session.notice.value != null)
        }
    }

    @Test fun aNewPairingReplacesTheOldOneOnlyWhenAllowed() = runTest {
        val session = connect(service, store, remember = true)
        val first = session.connection.value
        val saved = store.device!!
        service.state = "waiting"
        session.pair(remember = true)
        until { session.isWaiting }
        session.cancelPairing()
        assertSame(first, session.connection.value)
        assertTrue(store.device == saved && session.remembers.value)

        service.state = "allowed"
        session.pair(remember = true)
        until { session.connection.value !== first }
        until { saved.token in service.revoked }
        assertNotEquals(saved.token, store.device?.token)
    }

    @Test fun restartRestoresOnlyWhatWasKept() = runTest {
        connect(service, store, remember = false)
        assertNull(store.device)
        connect(service, store, remember = true)
        assertNotNull(store.device)

        service.down = true
        val session = makeSession(service, store)
        session.restore()
        until { session.restoreProblem.value != null }
        assertNotNull(store.device)
        service.down = false
        session.restore()
        until { session.connection.value != null && !session.restoring.value }

        service.revoked += service.known
        val last = makeSession(service, store)
        last.restore()
        until { last.notice.value != null }
        assertTrue(last.connection.value == null && store.device == null)
    }

    @Test fun aLinkOpenedDuringTheRestoreStaysOpen() = runTest {
        connect(service, store, remember = true)
        val session = makeSession(service, store)
        session.restore()
        session.open(FakeService.link())
        until { session.connection.value != null }
        assertTrue(session.pairing.value is Pairing.Confirm)
        session.cancelPairing()
        assertTrue(session.connection.value != null && store.device != null)
    }

    @Test fun aStoreThatFailsKeepsTheSession() = runTest {
        val session = connect(service, MemoryStore(works = false), remember = true)
        assertTrue(!session.remembers.value && session.notice.value != null)
        session.setRemember(true)
        assertFalse(session.remembers.value)
    }

    @Test fun revokedDeviceLosesEverythingItShowed() = runTest {
        service.shelfPages["|"] = page(row("a"))
        val session = connect(service, store, remember = true)
        val connection = session.connection.value!!
        connection.shelf.reload()
        val open = connection.page(connection.shelf.state.value.items[0])
        service.revoked += service.known
        open.open()
        assertTrue(session.connection.value == null && store.device == null && session.notice.value != null)
        assertTrue(connection.pages.isEmpty())
        // A late answer has nowhere to go.
        connection.shelf.reload()
        assertNull(session.connection.value)
    }

    @Test fun comingBackAfterRevocationEndsTheConnection() = runTest {
        val session = connect(service)
        service.down = true
        session.recheck()
        assertNotNull(session.connection.value)
        service.down = false
        service.revoked += service.known
        session.recheck()
        assertTrue(session.connection.value == null && session.notice.value != null)
    }

    @Test fun disconnectingTellsTheService() = runTest {
        val session = connect(service, store, remember = true)
        session.disconnect().join()
        assertTrue(session.connection.value == null && store.device == null && session.notice.value == null)
        assertEquals(service.known, service.revoked)
        val offline = connect(service, store, remember = true)
        service.down = true
        offline.disconnect().join()
        assertTrue(offline.connection.value == null && store.device == null)
        assertTrue("设备列表" in offline.notice.value!!)
    }

    @Test fun manualEntryNeedsHttpsAndAWholeCode() = runTest {
        val session = makeSession(service)
        session.open(ServiceMode.CLOUD, "http://cloud.example.com", FakeService.CODE)
        assertNotNull(session.failure)
        session.open(ServiceMode.CLOUD, " https://cloud.example.com ", FakeService.CODE + "\n")
        assertNull((session.pairing.value as Pairing.Confirm).link.route.certificate)
    }

    @Test fun nothingPrintsACodeOrACredential() = runTest {
        connect(service, store, remember = true)
        val link = PairingLink.parse(FakeService.link())
        for (text in listOf("$link", "${store.device}", "${Pairing.Confirm(link)}")) {
            assertFalse(FakeService.CODE in text || store.device!!.token in text)
        }
    }

    @Test fun givingUpAlsoForgetsTheEarlierDevice() = runTest {
        val service = FakeService()
        val route = PairingLink.parse(FakeService.link()).route
        service.known += listOf("old", "new")
        val store = MemoryStore(SavedDevice(ServiceMode.TEAM, route, "new", SavedDevice(ServiceMode.TEAM, route, "old")))
        service.down = true
        val session = makeSession(service, store)
        session.restore()
        testScheduler.runCurrent()
        service.down = false
        session.disconnect().join()
        assertEquals(setOf("old", "new"), service.revoked)
        assertNull(store.device)
    }

}
