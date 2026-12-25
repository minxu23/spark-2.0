package dev.sparkcloud.spark2.core

/** What takes room in the library of this phone without any use. */
class Unused(val pictures: List<Picture>, /** Files that were left when Spark was ended in the middle of a change. */ val remains: Int, val remainingBytes: Long) {
    data class Picture(val article: String, val title: String, val name: String, internal val digest: String, val bytes: Long, /** Something may still be going on with an article that changed within a day. */ val isRecent: Boolean)

    companion object {
        private val ENDINGS = listOf("jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "bmp", "svg")
        fun isPicture(name: String) = name.substringAfterLast('.', "").lowercase() in ENDINGS
    }
}
