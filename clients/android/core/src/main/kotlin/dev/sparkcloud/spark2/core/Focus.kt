package dev.sparkcloud.spark2.core

import java.io.IOException
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull

/** How 「最近关注」, 「机构观点」 and 「联网与花费」 belong to the session. The order of things is that of the iPhone. */

/** Why the research page has no topics, or that it has. */
sealed interface FocusStatus {
    data object Off : FocusStatus
    data object NeedsModel : FocusStatus
    /** 「联网与花费」 is off. */
    data object NeedsSpending : FocusStatus
    data class Working(val step: String) : FocusStatus
    data class Failed(val problem: String) : FocusStatus
    /** Too little was read to speak of a topic. */
    data object TooFew : FocusStatus
    data object Ready : FocusStatus
}

fun focusStatus(saved: RecentFocus.Saved, step: String?, model: ModelChoice?, isSpending: Boolean): FocusStatus = when {
    !saved.isOn -> FocusStatus.Off
    model == null -> FocusStatus.NeedsModel
    !isSpending -> FocusStatus.NeedsSpending
    step != null -> FocusStatus.Working(step)
    saved.problem != null -> FocusStatus.Failed(saved.problem)
    // Those that the person dropped, or that another account brought, say nothing about how much was read.
    saved.topics.isEmpty() && saved.dropped.isEmpty() && saved.made != null -> FocusStatus.TooFew
    else -> FocusStatus.Ready
}

/** The accounts that are connected now. */
val MobileSession.focusAccounts: Set<String> get() = setOfNotNull(openLibrary()?.guests?.service?.store?.identity?.file, connection.value?.store?.identity?.file)

/** Those of another account are not shown. */
fun MobileSession.focusTopics(saved: RecentFocus.Saved): List<FocusTopic> = if (saved.isOn && focusAccounts.containsAll(saved.accounts)) saved.topics else emptyList()

/** What was read in the articles of another account is not shown, nor that it was looked at. */
fun MobileSession.followedOrgs(saved: OrgViews.Saved): List<Org> {
    val here = focusAccounts
    return saved.orgs.map { if (here.containsAll(it.accounts)) it else it.copy(changes = emptyList(), checked = null, problem = null) }
}

/** Whether the model that was chosen can search the web itself. */
fun focusCanSearch(model: ModelChoice?) = model != null && FocusSearch.works(model.provider)

/** Reads what was kept. Cheap, and safe to call again. */
fun MobileSession.openFocus() {
    openLibrary() ?: return
    val root = library?.root ?: return
    recentFocus.open(root)
    orgViews.open(root)
    spending.open(root)
}

/** 「联网与花费」. Turning it off stops what goes on; turning it on begins what is due. */
fun MobileSession.setSpending(on: Boolean) {
    openFocus()
    spending.turn(on)
    if (!on) return recentFocus.turnWeb(false)
    work {
        updateFocus()
        updateOrgViews()
    }
}

fun MobileSession.setFocus(on: Boolean) {
    openFocus()
    recentFocus.turn(on)
    work { updateFocus() }
}

fun MobileSession.retryFocus() {
    recentFocus.forgetTry()
    work { updateFocus() }
}

private suspend fun MobileSession.githubText(address: String): String {
    val loader = standalone?.feeds ?: throw IOException("no network")
    return String(loader.load(address, null, null, mapOf("Accept" to "application/vnd.github+json")).data)
}

/** Lets a service that is being connected answer, so that its articles count too. */
private suspend fun MobileSession.awaitGuests() {
    withTimeoutOrNull(30_000) { restoring.first { !it } }
    openLibrary()?.guests?.refresh(always = false)
}

/** Writes the topics of the day when it is time for that. */
suspend fun MobileSession.updateFocus() {
    openFocus()
    val local = openLibrary() ?: return
    val assistant = episodes?.assistant ?: return
    assistant.reload()
    if (!spending.state.value.isOn || !recentFocus.state.value.isOn) return
    // Searching the web is what that switch allows.
    if (!recentFocus.state.value.usesWeb) recentFocus.turnWeb(true)
    val chosen = assistant.focusClient ?: return
    val client = chosen.wrapped(spending::metered)
    val canSearch = focusCanSearch(client.choice)
    if (!recentFocus.isDue(canSearch, now())) return
    awaitGuests()
    recentFocus.leave(focusAccounts)
    val now = now()
    // Another call may have been quicker.
    if (!recentFocus.isDue(canSearch, now)) return
    val here = focusAccounts
    recentFocus.start(client, ::githubText, now, { assistant.state.value.briefChoice == client.choice && spending.state.value.isOn }) {
        val library = library ?: throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.CLOSED)
        val states = local.store.freshStates()
        val articles = library.seen(now - FocusWriting.WINDOW, states, local.guests?.snapshot(), here)
        var accounts = library.accounts(articles.filter { !it.key.isAway }.map { it.key.id }, states)
        val service = local.guests?.service
        if (service != null && articles.any { it.key.isAway }) accounts = accounts + service.store.identity.file
        // Only the highlights are sent, so only their accounts count.
        val interests = local.interests(now, withProjects = false)
        val isOurs = here.containsAll(interests.accounts)
        RecentFocus.Input(articles, if (isOurs) interests.quotes else emptyList(), accounts + if (isOurs) interests.accounts else emptySet())
    }
}

/** What stands in the way, or null when it was added and is being looked at. */
fun MobileSession.addOrg(name: String): String? {
    openFocus()
    orgViews.add(name)?.let { return it }
    work { updateOrgViews() }
    return null
}

/** Looks at those whose week is over. */
suspend fun MobileSession.updateOrgViews() {
    openFocus()
    val local = openLibrary() ?: return
    val assistant = episodes?.assistant ?: return
    assistant.reload()
    if (!spending.state.value.isOn) return
    val chosen = assistant.focusClient ?: return
    if (orgViews.due(now()).isEmpty()) return
    val client = chosen.wrapped(spending::metered)
    awaitGuests()
    val here = focusAccounts
    orgViews.leave(here)
    if (!recentFocus.state.value.usesWeb) recentFocus.turnWeb(true)
    val web = recentFocus.state.value.usesWeb
    val now = now()
    // A round that searches stops when the web is turned off.
    orgViews.start(client, web, ::githubText, now, { assistant.state.value.briefChoice == client.choice && spending.state.value.isOn && (!web || recentFocus.state.value.usesWeb) }) { name ->
        val library = library ?: throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.CLOSED)
        val states = local.store.freshStates()
        val articles = library.naming(name, now - 365 * 86_400L, states, local.guests?.snapshot(), here)
        var accounts = library.accounts(articles.filter { !it.key.isAway }.map { it.key.id }, states)
        val service = local.guests?.service
        if (service != null && articles.any { it.key.isAway }) accounts = accounts + service.store.identity.file
        OrgViews.Material(articles, accounts)
    }
}
