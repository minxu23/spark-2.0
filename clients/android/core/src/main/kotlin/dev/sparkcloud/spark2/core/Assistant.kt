package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

/** Where the keys of the model services lie, by service. They stay on this device and in no backup. */
interface ModelKeys {
    /** Null when there is none. */
    fun key(name: String): String?
    /** An empty key takes it away. False when that did not work. */
    fun set(name: String, key: String): Boolean
}

/** 「助手与模型」: which model writes summaries, as the person chose it. Without a choice nothing is asked. */
class Assistant internal constructor(folder: File, private val keys: ModelKeys, private val load: ModelClient.Load) {
    @Serializable
    private data class Saved(
        val version: Int = 1,
        val provider: ModelChoice.Provider? = null,
        /** Every service keeps its own, so changing back needs no typing. */
        val models: Map<ModelChoice.Provider, String> = emptyMap(),
        val base: String = "",
        val isAutomatic: Boolean = false,
        /** The model for the brief of each service, where the person entered one. */
        val briefs: Map<ModelChoice.Provider, String> = emptyMap(),
        /** Null until the person said, and then it is on. */
        val writesBriefs: Boolean? = null,
    )

    data class State(
        /** Null until the person saved one. */
        val choice: ModelChoice? = null,
        /** Whether new episodes of the subscriptions are worked on without being asked for. */
        val isAutomatic: Boolean = false,
        /** The services that have a key. */
        val keyed: Set<ModelChoice.Provider> = emptySet(),
        val problem: String? = null,
        /** Whether the brief of the day is written when Spark is opened. It is on until the person turns it off. */
        val writesBriefs: Boolean = true,
        /** The model that writes it, with the service and the key of [choice]. Null without a key or without a name. */
        val briefChoice: ModelChoice? = null,
    )

    private val file = File(folder, "model.json")
    private var saved = try { file.contents()?.let { decodeOrNull<Saved>(String(it)) }?.takeIf { it.version == 1 } } catch (_: IOException) { null } ?: Saved()
    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    /** What waits only because of that choice is not wanted any more. */
    internal var automaticEnded: () -> Unit = {}
    internal var briefsEnded: () -> Unit = {}

    init { refresh() }

    /** Rises with every change of the model or the key. Work that began before must not go on with the old ones. */
    @Volatile private var turn = 0

    private fun stored(provider: ModelChoice.Provider) = keys.key(provider.name.lowercase())?.ifEmpty { null }
    private fun set(provider: ModelChoice.Provider, key: String) = keys.set(provider.name.lowercase(), key)

    /** The key of a compatible service lies together with the server that it belongs to, so that it never goes to another one. */
    private fun key(provider: ModelChoice.Provider): String? = stored(provider)?.let { text ->
        if (provider != ModelChoice.Provider.COMPATIBLE) text else text.substringAfter('\n').takeIf { text.substringBefore('\n') == server(saved.base).toString() }
    }

    /** The key store may only have been busy at the start. */
    internal fun reload() { if (saved.provider != null && state.value.choice == null) refresh() }

    private fun refresh() {
        val keyed = ModelChoice.Provider.entries.filter { key(it) != null }.toSet()
        val choice = saved.provider?.takeIf { it in keyed }?.let(::entered)?.takeIf { it.model.isNotEmpty() }
        val brief = choice?.let { ModelChoice(it.provider, briefModel(it.provider), it.base) }?.takeIf { it.model.isNotEmpty() }
        _state.update { State(choice, saved.isAutomatic, keyed, it.problem, saved.writesBriefs ?: true, brief) }
    }

    /** The model for the brief: the one entered, else the strong one that is suggested for this service. Empty where nobody can know one. */
    fun briefModel(provider: ModelChoice.Provider) = saved.briefs[provider] ?: provider.briefSuggestions.firstOrNull().orEmpty()

    /** False when it was not stored. An empty name goes back to the suggestion. */
    fun setBriefModel(model: String, provider: ModelChoice.Provider): Boolean {
        val name = model.trim()
        if (name == briefModel(provider)) return true
        val old = saved
        saved = saved.copy(briefs = if (name.isEmpty()) saved.briefs - provider else saved.briefs + (provider to name))
        val isKept = write()
        if (!isKept) saved = old
        refresh()
        return isKept
    }

    fun setWritesBriefs(on: Boolean) {
        val old = saved
        saved = saved.copy(writesBriefs = on)
        // Never spend money on a choice that will be forgotten, but do stop at once.
        if (!write() && on) saved = old
        refresh()
        if (!on) briefsEnded()
    }

    private fun write(): Boolean {
        val problem = try {
            file.parentFile.makeFolder()
            // It holds no key.
            file.replace(json.encodeToString(saved).toByteArray())
            null
        } catch (_: IOException) { "设置没有存下，请检查剩余空间。" }
        _state.update { it.copy(problem = problem) }
        return problem == null
    }

    fun setAutomatic(on: Boolean) {
        val old = saved
        saved = saved.copy(isAutomatic = on)
        // Never spend money on a choice that will be forgotten, but do stop at once.
        if (!write() && on) saved = old
        refresh()
        if (!on) automaticEnded()
    }

    /** What was entered for this service before. */
    fun entered(provider: ModelChoice.Provider) = ModelChoice(provider, saved.models[provider].orEmpty(), saved.base)

    private fun server(base: String) = ModelClient.address(base)?.let { it.host to it.port }

    /** What is wrong with an entry, before anything is saved or sent. */
    fun objection(new: ModelChoice, key: String): String? {
        val typed = key.trim()
        return when {
            new.model.isEmpty() -> "请选一个模型，或填模型名。"
            new.provider == ModelChoice.Provider.COMPATIBLE && ModelClient.address(new.base) == null -> "接口地址要以 https:// 开头，到 /v1 为止。"
            typed.isEmpty() && key(new.provider) == null -> "请填密钥。"
            typed.any { it !in '!'..'~' } -> "密钥里夹着空格或别的字符，请检查一下。"
            // The old key belongs to the old address.
            typed.isEmpty() && new.provider == ModelChoice.Provider.COMPATIBLE && server(new.base) != server(saved.base) -> "换了接口地址，请重新填这个地址的密钥。"
            else -> null
        }
    }

    /** An empty key keeps the one that is there. Returns what went wrong. */
    fun save(new: ModelChoice, key: String): String? {
        objection(new, key)?.let { return it }
        val typed = key.trim()
        val old = saved
        val oldKey = stored(new.provider)
        if (typed.isNotEmpty() && !set(new.provider, if (new.provider == ModelChoice.Provider.COMPATIBLE) "${server(new.base)}\n$typed" else typed)) return "密钥存不进这台设备。"
        saved = saved.copy(provider = new.provider, models = saved.models + (new.provider to new.model), base = if (new.provider == ModelChoice.Provider.COMPATIBLE) new.base else saved.base)
        val isKept = write()
        if (!isKept) {
            // Otherwise the new key would go to the old address after a restart.
            saved = old
            if (typed.isNotEmpty()) set(new.provider, oldKey.orEmpty())
        }
        if (isKept) turn += 1
        refresh()
        return if (isKept) null else state.value.problem
    }

    fun removeKey(provider: ModelChoice.Provider) {
        val isGone = set(provider, "")
        turn += 1
        _state.update { it.copy(problem = if (isGone) null else "密钥没有删掉，请再试一次。") }
        refresh()
        // Another key later is no permission to spend again without being asked.
        if (provider == saved.provider && state.value.choice == null && saved.isAutomatic) setAutomatic(false)
    }

    class Test(val works: Boolean, val words: String)

    /** One short question to the model, with what is entered and without saving it. */
    suspend fun test(new: ModelChoice, key: String): Test {
        objection(new, key)?.let { return Test(false, it) }
        val client = ModelClient(new, key.trim().ifEmpty { key(new.provider).orEmpty() }, load = load)
        return try { Test(true, "连上了，模型回答：" + client.complete("只回答两个字：可以", 512, 60).firstPoints(20)) }
        catch (_: ModelClient.Interrupted) { Test(false, "没有网络，连上后再试。") }
        catch (failure: ModelClient.Failure) { Test(false, failure.message.orEmpty()) }
    }

    /** The model to ask, or null when the person has not chosen one. */
    internal val client: ModelClient? get() = state.value.choice?.let { choice -> key(choice.provider)?.let { key -> turn.let { now -> ModelClient(choice, key, { turn == now }, load) } } }
    /** The same model for 「最近关注」 and 「机构观点」, which have switches of their own. */
    internal val focusClient: ModelClient? get() = state.value.briefChoice?.let { asked ->
        key(asked.provider)?.let { key -> turn.let { now -> ModelClient(asked, key, { turn == now && state.value.briefChoice == asked }, load) } }
    }
    internal val briefClient: ModelClient? get() = state.value.briefChoice?.let { asked ->
        key(asked.provider)?.let { key -> turn.let { now -> ModelClient(asked, key, { turn == now && state.value.briefChoice == asked && state.value.writesBriefs }, load) } }
    }
}
