package dev.sparkcloud.spark2.core

import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/** The file is there in its old or in its new form, and never in between. */
@Throws(IOException::class)
internal fun File.replace(data: ByteArray) {
    val next = File(parentFile, ".$name.new")
    try {
        FileOutputStream(next).use {
            it.write(data)
            it.fd.sync()
        }
        Files.move(next.toPath(), toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
    } catch (problem: IOException) {
        next.delete()
        throw problem
    }
}

@Throws(IOException::class)
internal fun File.makeFolder() { Files.createDirectories(toPath()) }

/** Null only when there is no such file. Everything else that goes wrong is a problem of its own. */
@Throws(IOException::class)
internal fun File.contents(): ByteArray? = try { Files.readAllBytes(toPath()) } catch (_: java.nio.file.NoSuchFileException) { null }
