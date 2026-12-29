package dev.sparkcloud.spark2.core

import java.io.*
import java.net.Socket
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test

class AccessoryLinkTest {
    @Test fun pinnedPersonalOnly() = runTest {
        val calls = mutableListOf<Transport.Message>()
        var port: Int? = null
        val transport = PersonalTransport(Transport { calls += it; Transport.Reply(200, "") }) { port }
        fun request(pin: String?, path: String = "/v1/file") =
            Transport.Message("https://mac$path", "token", "body", pin, Transport.Limits(5, 10), false, raw = true)
        val message = request("a".repeat(64))
        transport.send(message)
        assertSame(message, calls.single())
        port = 12345
        for (bad in listOf(
            request(null), request("bad"), request(message.certificate, ""),
            request(message.certificate, "/other"), request(message.certificate, "/v1/../v1/file"),
            request(message.certificate, "/v1/file part")
        )) {
            try { transport.send(bad); fail() } catch (_: ReadingProblem) {}
        }
        transport.send(message)
        assertEquals(2, calls.size)
        with(calls.last()) {
            assertEquals("https://127.0.0.1:12345/v1/file", url)
            assertEquals(message.certificate, certificate)
            assertEquals(message.bearer, bearer)
            assertEquals(message.body, body)
            assertSame(message.limits, limits)
            assertTrue(once && raw)
        }
    }

    @Test fun unplugDoesNotReplayOverLan() = runTest {
        var port: Int? = 10240
        val calls = mutableListOf<String>()
        val transport = PersonalTransport(Transport { calls += it.url; Transport.Reply(200, "") }) { port }
        val request = Transport.Message("https://mac/v1/upload", "", "", "a".repeat(64), Transport.Limits(2, 3), false)
        transport.round {
            transport.send(request)
            port = null
            try { transport.send(request); fail() } catch (problem: ReadingProblem) {
                assertEquals(ReadingProblem.Kind.UNREACHABLE, problem.kind)
            }
        }
        assertEquals(listOf("https://127.0.0.1:10240/v1/upload"), calls)
        transport.round { transport.send(request) }
        assertEquals(request.url, calls.last())
    }

    @Test fun hostStopReleasesPortOnce() {
        val input = PipedInputStream()
        val host = PipedOutputStream(input)
        val ended = CountDownLatch(1)
        val count = java.util.concurrent.atomic.AtomicInteger()
        val link = AccessoryLink(input, ByteArrayOutputStream(), input) {
            count.incrementAndGet()
            ended.countDown()
        }
        link.use {
            link.start()
            host.write(byteArrayOf(3, 0, 0, 0, 0, 0, 0))
            host.flush()
            assertTrue(ended.await(3, TimeUnit.SECONDS))
        }
        assertEquals(1, count.get())
        host.close()
    }

    @Test fun framingAndDisconnect() {
        val receive = PipedInputStream(32768)
        val host = PipedOutputStream(receive)
        val sent = ByteArrayOutputStream()
        val ended = CountDownLatch(1)
        AccessoryLink(receive, sent, receive) { ended.countDown() }.use { link ->
            link.start()
            Socket("127.0.0.1", link.port).use { socket ->
                socket.soTimeout = 3000
                val data = ByteArray(57) { it.toByte() }
                socket.getOutputStream().write(data)
                val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
                while (sent.size() < 72 && System.nanoTime() < deadline) Thread.sleep(5)
                val packet = ByteBuffer.wrap(sent.toByteArray())
                assertEquals(1, packet.get().toInt())
                val id = packet.int
                assertEquals(0, packet.short.toInt())
                assertEquals(65, packet.remaining())
                host.write(sent.toByteArray(), 7, 65)
                host.flush()
                assertArrayEquals(data, socket.getInputStream().readNBytes(data.size))
                host.write(byteArrayOf(2, 0, 0, 0, id.toByte(), -1, -1))
                host.flush()
                assertTrue(ended.await(3, TimeUnit.SECONDS))
                assertEquals(-1, socket.getInputStream().read())
            }
        }
    }
}
