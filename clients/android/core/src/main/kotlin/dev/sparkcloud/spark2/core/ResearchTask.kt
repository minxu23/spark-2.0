package dev.sparkcloud.spark2.core

import kotlinx.serialization.Serializable

/** The scope names revisions, never their contents. Money is in millionths of a US dollar. */
@Serializable
data class ResearchTask(
    val id: String, val kind: Kind, val question: String, val place: Place,
    val scope: Scope, val consent: Consent? = null,
) {
    enum class Kind { topic, tracking }
    enum class Place { mac, team, cloud }
    enum class Refusal { stranger, material, localOnly, consent }
    internal enum class Permission { cloudModel, localOnly, readOnly }
    internal enum class Health { normal, limited, withheld }

    @Serializable data class Scope(val space: String, val member: String, val materials: List<Source>)
    @Serializable data class Source(val material: String, val revision: String)
    @Serializable data class Consent(val usesCloudModel: Boolean, val limit: Long, val until: Long)
    internal class Material(val revision: String, val permission: Permission, val health: Health)

    internal fun refusal(space: String, member: String, library: Map<String, Material>, usesCloudModel: Boolean, now: Long): Refusal? {
        if (scope.space != space || scope.member != member) return Refusal.stranger
        val local = place == Place.mac && !usesCloudModel
        for (source in scope.materials) {
            val item = library[source.material] ?: return Refusal.material
            if (item.revision != source.revision || item.health == Health.withheld || item.permission == Permission.readOnly) return Refusal.material
            if (!local && item.permission == Permission.localOnly) return Refusal.localOnly
        }
        if (!local && (consent == null || consent.until <= now || usesCloudModel && !consent.usesCloudModel)) return Refusal.consent
        return null
    }
}

@Serializable
data class ResearchProgress(
    val task: String, val number: Int, val state: State, val done: Int, val all: Int, val spent: Long,
    val at: Long, val refusal: ResearchTask.Refusal? = null, val result: String? = null,
) {
    enum class State { waiting, running, paused, refused, failed, finished }

    internal fun follows(earlier: ResearchProgress?) = earlier == null ||
        (task == earlier.task && number > earlier.number && earlier.state != State.finished)
}
