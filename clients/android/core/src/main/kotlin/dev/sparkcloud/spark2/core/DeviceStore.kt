package dev.sparkcloud.spark2.core

import kotlinx.serialization.Serializable

/** What this phone needs to reach its service again after a restart. */
@Serializable
data class SavedDevice(
    val service: ServiceMode,
    val route: ServiceRoute,
    val token: String,
    /** The device this one replaces once it is allowed. At most one. It comes back when the new pairing fails. */
    val earlier: SavedDevice? = null,
) {
    override fun toString() = "SavedDevice(${service.key})"

    fun encoded(): ByteArray = json.encodeToString(serializer(), this).toByteArray()

    companion object {
        fun decoded(data: ByteArray): SavedDevice? = decodeOrNull<SavedDevice>(String(data, Charsets.UTF_8))
    }
}

interface DeviceStore {
    fun load(): SavedDevice?
    /** False when the credential could not be kept. The connection then ends with the app. */
    fun save(device: SavedDevice): Boolean
    /** False when a saved credential is still there. */
    fun clear(): Boolean
}
