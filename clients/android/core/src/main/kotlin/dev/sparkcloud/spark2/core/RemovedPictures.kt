package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import kotlinx.serialization.encodeToString

/** The phone remembers its own removals separately from the latest list sent by the Mac. */
internal class RemovedPictures(private val root: File) {
    private val own = File(root, ".removed-pictures.json")
    private val mac = File(root, ".removed-pictures-mac.json")

    fun known() = read(own).toSet() + read(mac)

    /** Called under the library lock. Undo forgets only what this removal added. */
    fun add(vararg keys: String?): List<String> {
        val previous = read(own)
        val added = keys.filterNotNull().filterNot { it in previous }
        if (added.isNotEmpty()) write(own, (previous + added).takeLast(2000))
        return added
    }

    fun remove(keys: List<String>) {
        if (keys.isNotEmpty()) write(own, read(own) - keys.toSet())
    }

    /** Only the addresses are available for subscription pictures. */
    fun unwelcome(text: String, recorded: Set<String>? = null): String {
        val references = PictureRemoval.references(text)
        if (references.isEmpty()) return text
        val unwanted = recorded ?: known()
        val networks = AdPictures.places(text, null, emptyMap(), references) { emptyList() }
        val matches = references.filter { it.target in networks || PictureRemoval.plain(it.target) in unwanted }
        return if (matches.isEmpty()) text else PictureRemoval.removing(matches, text)
    }

    fun keepMac(digests: List<String>) {
        if (digests != read(mac)) write(mac, digests)
    }

    private fun read(file: File): List<String> = try {
        file.contents()?.let { decodeOrNull<List<String>>(String(it)) }.orEmpty()
    } catch (_: IOException) { emptyList() }

    private fun write(file: File, digests: List<String>) {
        try {
            root.makeFolder()
            file.replace(json.encodeToString(digests).toByteArray())
        } catch (_: IOException) {
            // The picture may come back in a new article. The edit itself still stands.
        }
    }
}
