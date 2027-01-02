package dev.sparkcloud.spark2

import dev.sparkcloud.spark2.core.Transport
import java.util.Base64
import org.json.JSONArray
import org.json.JSONObject

/** A small service for the screens. The rules of the real one are tried in the tests of `core`. */
class TrialService : Transport {
    private class Article(var title: String, var body: String, var isShared: Boolean, val owner: String = "owner") {
        var rev = 1
        var category = "信息"
        var source = "合成来源"
        var isArchived = false
        var version = 0
        val fields = JSONObject().put("marksByID", JSONObject())
        val marks: JSONObject get() = fields.getJSONObject("marksByID")
    }

    /** What a Cloud can do besides, with one source, one post and what was published here. */
    var isCloud = false
    private val square = Square()
    var hasResearch = false
    var takesResearch = false
    var cloudResearch = false
    var duringStart: (suspend () -> Unit)? = null
    val cloudTasks = mutableMapOf<String, JSONObject>()
    private val research = Research()
    fun revokeTestMaterial() { research.revoked = true }
    private val articles = java.util.Collections.synchronizedMap(sortedMapOf<String, Article>())

    fun put(id: String, title: String, body: String, isShared: Boolean = false, owner: String = "owner") { articles[id] = Article(title, body, isShared, owner) }
    fun body(id: String) = articles[id]?.body
    /** When this device came before, as `visit` answers. */
    var visited: Long? = null
    fun file(id: String, category: String, source: String) = articles.getValue(id).let { it.category = category; it.source = source }
    fun isStarred(id: String) = articles[id]?.fields?.optBoolean("starred") == true
    fun note(id: String, mark: String): String? = articles[id]?.marks?.optJSONObject(mark)?.optString("note")
    fun marks(id: String, marks: String) { articles.getValue(id).run { fields.put("marksByID", JSONObject(marks)); version += 1 } }

    override suspend fun send(message: Transport.Message): Transport.Reply {
        val input = JSONObject(message.body)
        fun reply(vararg fields: Pair<String, Any?>, status: Int = 200) = Transport.Reply(status, JSONObject().apply { fields.forEach { (name, value) -> put(name, value ?: JSONObject.NULL) } }.toString())
        val id = input.optString("id").ifEmpty { input.optJSONObject("target")?.optString("id").orEmpty() }
        val article = articles[id]
        fun row(id: String, it: Article) = JSONObject().put("kind", "doc").put("id", id).put("title", it.title).put("rev", it.rev).put("updated", System.currentTimeMillis() / 1000).put("owner", it.owner)
            .put("shared", it.isShared).put("category", it.category).put("source", it.source).put("size", it.body.toByteArray().size).put("summary", "").put("read", false).put("starred", it.fields.optBoolean("starred")).put("later", false).put("notes", it.marks.length())
        return when (message.url.substringAfterLast('/')) {
            "redeem" -> reply("token" to input.getString("next"))
            "pair_status" -> reply("id" to "phone", "state" to "allowed", "expires" to System.currentTimeMillis() / 1000 + 30 * 86_400, "service" to "team")
            "pair_leave" -> reply("revoked" to true)
            "capabilities" -> reply("version" to 1, "workspace" to "synthetic", "service" to "team", "member" to "owner", "role" to "owner", "paired" to true, "reading" to true,
                                    *listOf("publicSources", "publicMarks", "publicationHistory", "publicationPictures", "publicationLayout").map { it to isCloud }.toTypedArray(),
                                    "research" to if (cloudResearch) JSONObject("""{"version":2,"topic":true,"tracking":true,"materials":50}""") else null,
                                    "investment" to JSONObject().put("available", false).put("phone", hasResearch).put("upload", takesResearch),
                                    "library" to JSONObject("""{"version":1,"labels":true,"filters":true,"lists":true,"brief":false,"visits":true,"sizes":true}"""), "continuity" to JSONObject("""{"version":1,"personal":true,"exactMarks":true}"""))
            "research_list" -> reply("items" to JSONArray(cloudTasks.values))
            "research_stop" -> {
                val row = cloudTasks.getValue(id)
                row.put("number", row.getInt("number") + 1).put("state", "finished").put("at", 2)
                Transport.Reply(200, row.toString())
            }
            "research_findings" -> {
                val finding = JSONObject("""{"sequence":1,"material":"sample","reason":"added","at":2}""")
                    .put("word", cloudTasks.getValue(id).getString("question")).put("title", articles.getValue("sample").title)
                reply("items" to JSONArray().put(finding), "next" to 1, "hasMore" to false, "waiting" to 0, "missed" to 0)
            }
            "research_prepare" -> {
                val materials = input.getJSONArray("materials")
                val offered = JSONArray()
                for (i in 0 until materials.length()) offered.put(JSONObject().put("material", materials.getString(i))
                    .put("revision", "r1").put("usable", true))
                reply("materials" to offered, "most" to 420000, "parts" to 1, "skipped" to 0, "left" to 3000000,
                    "model" to JSONObject("""{"provider":"synthetic","name":"合成模型"}"""))
            }
            "research_start" -> {
                val task = input.getJSONObject("task")
                val key = task.getString("id")
                val row = JSONObject("""{"number":1,"state":"waiting","done":0,"all":0,"spent":0,"at":1}""")
                    .put("task", key).put("kind", task.getString("kind")).put("question", task.getString("question"))
                    .put("materials", task.getJSONObject("scope").getJSONArray("materials").length())
                    .put("limit", task.getJSONObject("consent").getLong("limit"))
                cloudTasks[key] = row
                duringStart?.invoke()
                Transport.Reply(200, row.toString())
            }
            "shelf" -> reply("items" to JSONArray(articles.filter { !it.value.isArchived && (input.optString("owned") != "mine" || it.value.owner == "owner") && input.optString("query") in it.value.body }.map { row(it.key, it.value) }), "next" to null)
            "shelf_facets" -> reply("total" to articles.size, "mine" to articles.size, "categories" to JSONArray(), "sources" to JSONArray(), "lists" to JSONObject("""{"starred":0,"later":0,"unread":1,"notes":0}"""))
            "visit" -> reply("since" to visited, "count" to 0)
            "versions" -> reply(*articles.filter { !it.value.isArchived }.map { it.key to it.value.rev }.toTypedArray())
            "pull" -> reply("items" to JSONArray(), "next" to null)
            "read" -> if (article == null) reply("error" to "not_found", status = 404) else
                reply("id" to id, "title" to article.title, "rev" to article.rev, "owner" to article.owner, "archived" to article.isArchived, "shared" to article.isShared, "body" to article.body, "attachments" to JSONArray())
            "reader" -> if (article == null) reply("error" to "not_found", status = 404) else
                reply("kind" to "doc", "id" to id, "title" to article.title, "rev" to article.rev, "updated" to 1_800_000_000, "body" to article.body, "summary" to "", "section" to "body", "paragraph" to 0,
                      "marks" to JSONArray("""[{"section":"body","paragraph":0,"note":"在网页版写的批注"}]"""), "version" to 0, "owner" to article.owner, "shared" to article.isShared)
            "reading_save" -> reply("version" to input.getInt("version") + 1)
            "put" -> {
                val new = article ?: Article("", "", false).also { it.rev = 0; articles[id] = it }
                if (new.rev != input.getInt("base")) return reply("error" to "revision_conflict", status = 409)
                new.title = input.getString("title")
                new.body = input.getString("body")
                new.rev += 1
                new.isShared = false
                reply("id" to id, "rev" to new.rev)
            }
            "archive", "restore" -> if (article == null || article.rev != input.getInt("rev")) reply("error" to "revision_conflict", status = 409) else {
                article.isArchived = message.url.substringAfterLast('/') == "archive"
                article.isShared = false
                article.rev += 1
                reply("id" to id, "rev" to article.rev, "archived" to article.isArchived)
            }
            "personal_get" -> if (article == null) reply("error" to "not_found", status = 404) else reply("version" to article.version, "rev" to article.rev, "fields" to JSONObject(article.fields.toString()))
            "personal_patch" -> {
                if (article == null || input.getInt("baseVersion") != article.version) return reply("error" to "revision_conflict", status = 409)
                val set = input.optJSONObject("set") ?: JSONObject()
                for (name in set.keys()) {
                    val value = set.get(name)
                    if (name != "marksByID") { article.fields.put(name, value); continue }
                    for (mark in (value as JSONObject).keys()) {
                        val old = article.marks.optJSONObject(mark) ?: JSONObject().put("updatedAt", 5)
                        val change = value.getJSONObject(mark)
                        change.keys().forEach { old.put(it, change.get(it)) }
                        if (change.length() > 1) old.put("state", "current")
                        article.marks.put(mark, old)
                    }
                }
                article.version += 1
                reply("version" to article.version, "confirmedAt" to 9)
            }
            "investment_list", "investment_today", "investment_get", "investment_write", "investment_create", "investment_material_read" ->
                Transport.Reply(200, research.answer(message.url.substringAfterLast('/'), input) { articles.getValue(it).body }.toString())
            else -> square.answer(message.url.substringAfterLast('/'), input, article?.body)?.let { Transport.Reply(200, it.toString()) } ?: reply("error" to "unexpected", status = 500)
        }
    }

    /** One project of a research, without the rules of the real service. */
    private class Research {
        @Volatile var revoked = false
        private val today = java.time.LocalDate.now()
        private val records = mutableListOf<JSONObject>()
        private val texts = mutableMapOf("m2" to "## 洞见\n份额增长不等于完成认证。\n\n## 核对清单\n交叉检查供货名单。", "m1" to "第一季度出货平稳。\n\n主要客户把两家供应商增加到三家，**新供应商**的份额约一成。\n\n后面还有几段。")
        private val projects = mutableListOf(project("p1", "供应链重组", "competition"))
        private var seq = 0

        private fun project(id: String, name: String, kind: String) = JSONObject().put("id", id).put("kind", kind).put("state", "active").put("lead", "owner").put("rev", 1).put("seq", 1).put("created", 1).put("updated", System.currentTimeMillis() / 1000 - 90_000)
            .put("data", JSONObject().put("name", name).put("timezone", "Asia/Shanghai")).put("access", "lead").put("readonly", false)
        private fun add(type: String, id: String, data: String, rev: Int = 1) { seq += 1; records += JSONObject().put("type", type).put("id", id).put("rev", rev).put("at", System.currentTimeMillis() / 1000 - 86_400).put("author", "owner").put("seq", seq).put("data", JSONObject(data)) }

        init {
            add("thesis", "t1", """{"statement":"主要客户会在一年内引入第三家供应商","status":"partial","owner":"owner","nextReview":"$today","reason":"两家客户已开始认证"}""", 2)
            add("thesis", "t2", """{"statement":"现有供应商的份额会降到五成以下","status":"pending","owner":"other","nextReview":"${today.plusMonths(2)}"}""")
            add("evidence", "e1", """{"material":"m1","position":{"section":"body","paragraph":1},"nature":"third"}""")
            add("link", "l1", """{"evidence":"e1","target":{"type":"thesis","id":"t1"},"relation":"supports"}""")
            add("evidence", "e2", """{"material":"m1","position":{"section":"body","paragraph":0,"start":4,"end":8},"nature":"third"}""")
            add("link", "l2", """{"evidence":"e2","target":{"type":"thesis","id":"t1"},"relation":"opposes"}""")
            add("task", "k1", """{"question":"新供应商的认证周期有多长？","owner":"owner","blocking":false,"state":"open","due":"${today.plusDays(9)}"}""")
            add("metric", "q1", """{"name":"新供应商份额","unit":"%","scope":"consolidated","span":"single"}""")
            for ((n, value) in listOf(2 to "8.5", 3 to "10.2")) add("observation", "o$n", """{"metric":"q1","period":{"type":"quarter","year":${today.year - 1},"n":$n,"end":"${today.year - 1}-0${n * 3}-30"},"kind":"actual","value":"$value","confirmed":${n == 2}}""")
            add("event", "v1", """{"title":"客户公布年度供应商名单","date":"${today.plusDays(20)}","status":"expected"}""")
            add("report", "r1", """{"title":"第三季度复核","material":"m2","materials":["m1"],"asOf":"$today"}""")
            add("decision", "d1", """{"kind":"diary","action":"track","reason":"等年度名单公布后再看一次。"}""")
        }

        fun answer(operation: String, input: JSONObject, body: (String) -> String): JSONObject = when (operation) {
            "investment_list" -> JSONObject().put("items", JSONArray(projects)).put("next", JSONObject.NULL)
            "investment_today" -> JSONObject().put("items", JSONArray(projects.map { one -> JSONObject().put("id", one.getString("id")).put("name", one.getJSONObject("data").getString("name")).put("due", JSONArray(if (one.getString("id") == "p1") due() else emptyList<Any>())) })).put("next", JSONObject.NULL)
            "investment_get" -> JSONObject().put("project", projects.first { it.getString("id") == input.getString("id") }).put("records", JSONArray(if (input.getString("id") == "p1") records.filter { it.getInt("seq") > input.getInt("since") } else emptyList<Any>())).put("next", JSONObject.NULL).put("view", "")
                .put("members", JSONArray("""[{"member":"owner","name":"我","active":true},{"member":"other","name":"青禾","active":true}]""")).put("materials", JSONArray(texts.keys.map { JSONObject().put("id", it).put("owner", "owner").put("title", if (it == "m1") "行业周报：供应商名单" else "服务上的文章").put("digest", it).put("readable", !revoked).put("excerpts", JSONObject().put("e1", "不得显示的旧摘录")) }))
                .put("today", "$today").put("due", JSONArray(due())).put("locked", JSONArray())
            "investment_material_read" -> JSONObject().put("id", input.getString("material")).put("title", "行业周报：供应商名单").put("body", texts[input.getString("material")]).put("summary", if (input.getString("material") == "m2") "两家客户启动了新一轮认证。" else "")
            "investment_create" -> { projects += project("p${projects.size + 1}", input.getJSONObject("data").getString("name"), input.getString("kind")); JSONObject().put("id", "p${projects.size}").put("rev", 1) }
            else -> {
                input.optJSONObject("material")?.let { texts[it.getString("id")] = it.optString("text").ifEmpty { body(it.getJSONObject("source").getString("id")) } }
                val changes = input.getJSONArray("changes")
                if (input.getString("id") == "p1") for (index in 0 until changes.length()) changes.getJSONObject(index).let { add(it.getString("type"), it.getString("id"), it.getJSONObject("data").toString(), it.getInt("base") + 1) }
                JSONObject().put("id", input.getString("id")).put("rev", seq)
            }
        }

        private fun due() = records.last { it.getString("id") == "t1" }.getJSONObject("data").let { data -> if (data.optString("nextReview") > "$today") emptyList() else listOf(JSONObject().put("key", "due:t1").put("date", "$today").put("type", "thesis").put("id", "t1").put("label", data.getString("statement"))) }
    }

    private class Square {
        private var follows = false
        private var counts = false
        private val posts = mutableListOf(post(2, "周末读到的一篇好文章", "写得很清楚，推荐给大家。\n\n［图片 1］\n\n" + "这里是正文，说了几件值得留意的事。".repeat(30), "青禾", 1))
        private fun post(seq: Int, title: String, text: String, nickname: String, pictures: Int = 0) =
            JSONObject().put("id", "post$seq").put("kind", "clip").put("title", title).put("text", text).put("nickname", nickname).put("created", System.currentTimeMillis() / 1000 - 7200).put("withdrawn", 0).put("seq", seq).put("url", "https://example.org/$seq").put("pictures", pictures).put("mine", seq > 2)

        fun answer(operation: String, input: JSONObject, body: String?): JSONObject? = when (operation) {
            "public_sources" -> JSONObject().put("sources", JSONArray(listOf(
                JSONObject().put("id", "s1").put("name", "合成日报").put("kind", "info").put("about", "每天一篇，讲一件技术上的事。").put("followed", follows).put("checked", System.currentTimeMillis() / 1000 - 600),
                JSONObject().put("id", "s2").put("name", "合成播客").put("kind", "podcast").put("followed", false).put("limited", true)))).put("suggestions", JSONArray(listOf(JSONObject().put("id", "q").put("name", "另一个来源").put("kind", "info").put("url", "https://example.org/feed"))))
            "public_follow" -> { follows = input.getBoolean("follow"); JSONObject().put("id", input.getString("id")).put("followed", follows) }
            "public_latest" -> JSONObject().put("items", JSONArray(if (follows) listOf("一项新功能的来历", "三种做法的比较").mapIndexed { index, title -> JSONObject().put("id", "i$index").put("source", "s1").put("sourceName", "合成日报").put("kind", "info").put("title", title).put("url", "https://example.org/i$index").put("at", System.currentTimeMillis() / 1000 - 3600) } else emptyList<Any>()))
            "publication_list" -> JSONObject().put("items", JSONArray(posts.sortedByDescending { it.getInt("seq") }))
            "publication_history" -> JSONObject().put("items", JSONArray(posts.filter { it.getBoolean("mine") }.sortedByDescending { it.getInt("seq") }))
            "publication_prepare" -> if (input.has("anchor")) JSONObject().put("title", "服务上的文章").put("quote", "第一段，说说同步。").put("listed", true)
                else JSONObject().put("title", "服务上的文章").put("text", body).put("url", "").put("rev", 1).put("notes", 1).put("images", 0).put("localPaths", false).put("pictures", JSONArray())
            "publication_picture" -> JSONObject().put("data", PICTURE)
            "publication_publish" -> { posts += post(posts.size + 2, input.getString("title"), input.getString("text"), input.getString("nickname")); JSONObject().put("id", "new").put("withdrawn", 0) }
            "public_count", "public_marks" -> { if (operation == "public_count") counts = input.getBoolean("count"); JSONObject().put("listed", true).put("counting", counts).put("counts", JSONArray(listOf(JSONObject().put("paragraph", 0).put("count", 4))))
                .put("notes", JSONArray(listOf(JSONObject().put("id", "n").put("text", "> 第二段。\n\n这一点我也有同感。").put("nickname", "青禾").put("created", 1_800_000_000).put("paragraph", 1)))) }
            else -> null
        }
    }

    companion object {
        var PICTURE = ""

        private val CONTENT = JSONObject().put("spark", 1).put("service", "team").put("at", JSONArray(listOf("https://synthetic.local:18763"))).put("cert", "0f".repeat(32)).put("code", "c".repeat(43))
        val LINK = "spark2://pair?d=" + Base64.getUrlEncoder().withoutPadding().encodeToString(CONTENT.toString().toByteArray())
    }
}
