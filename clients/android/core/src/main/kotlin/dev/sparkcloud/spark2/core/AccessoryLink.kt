package dev.sparkcloud.spark2.core

import java.io.Closeable
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

/** One framed USB connection to a Mac. Payloads are opaque TLS records, never decoded here.
 * The Mac Personal server closes the connection after each HTTP response. */
class AccessoryLink(
    private val input: InputStream,
    private val output: OutputStream,
    private val descriptor: Closeable,
    private val ended: (AccessoryLink) -> Unit,
) : Closeable {
    private val listener = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))
    val port = listener.localPort
    private val closed = AtomicBoolean()
    @Volatile private var active: Exchange? = null
    private class Exchange(val id: Int, val socket: Socket)

    fun start() {
        worker("Spark USB receive") { receive() }
        worker("Spark USB send") {
            var id = 0
            while (!closed.get()) {
                val socket = listener.accept()
                socket.use {
                    val current = Exchange(++id, socket)
                    active = current
                    try {
                        // Publish first so close() can interrupt this socket if it races accept().
                        if (closed.get()) return@worker
                        socket.soTimeout = 8_000
                        frame(OPEN, id)
                        val bytes = ByteArray(PAYLOAD)
                        val stream = socket.getInputStream()
                        while (active === current && !closed.get()) {
                            val count = try { stream.read(bytes) } catch (_: IOException) { break }
                            if (count < 0) break
                            socket.soTimeout = 180_000
                            frame(DATA, id, bytes, count)
                        }
                    } finally {
                        active = null
                        if (!closed.get()) frame(CLOSE, id)
                    }
                }
            }
        }
    }

    private fun worker(name: String, run: () -> Unit) = thread(name = name, isDaemon = true) {
        try { run() } catch (_: IOException) {
            // Unplugging closes both endpoints.
        } finally { close() }
    }

    // Avoid a packet ending exactly on a USB bulk boundary. AOA reads consume a whole transfer.
    private fun frame(type: Int, id: Int, bytes: ByteArray = EMPTY, length: Int = 0) {
        val packet = ByteBuffer.allocate(packetSize(length)).put(type.toByte()).putInt(id).putShort(length.toShort())
        packet.put(bytes, 0, length)
        output.write(packet.array())
    }

    private fun receive() {
        val bytes = ByteArray(16384)
        var used = 0
        while (!closed.get()) {
            val n = input.read(bytes, used, bytes.size - used)
            if (n <= 0) throw EOFException()
            used += n
            if (used < HEADER) continue
            val packet = ByteBuffer.wrap(bytes)
            val type = packet.get().toInt()
            val id = packet.int
            val length = packet.short.toInt() and 65535
            if (length > PAYLOAD || !(type == DATA && length > 0 || type == CLOSE && length == 0))
                throw IOException("Invalid USB packet")
            val total = packetSize(length)
            if (used < total) continue
            if (used != total || (total > HEADER + length && bytes[total - 1] != 0.toByte())) throw IOException("Invalid USB length")
            used = 0
            if (type == CLOSE && id == 0) return
            val peer = active?.takeIf { it.id == id } ?: continue
            if (type == CLOSE) peer.socket.close() else try {
                peer.socket.getOutputStream().write(bytes, HEADER, length)
            } catch (_: IOException) {
                peer.socket.close()
            }
        }
    }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        runCatching { listener.close() }
        runCatching { active?.socket?.close() }
        runCatching { descriptor.close() }
        ended(this)
    }

    companion object {
        const val HEADER = 7
        const val PAYLOAD = 15 * 1024
        const val OPEN = 1
        const val DATA = 2
        const val CLOSE = 3
        private val EMPTY = ByteArray(0)
        internal fun packetSize(payload: Int) = HEADER + payload + if ((HEADER + payload) % 64 == 0) 1 else 0
    }
}
