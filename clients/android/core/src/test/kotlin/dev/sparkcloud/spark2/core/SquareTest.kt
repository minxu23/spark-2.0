package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.util.Base64
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The public side of a Cloud. The rules are in `contracts/api/公共订阅与广场.md`. */
@OptIn(ExperimentalCoroutinesApi::class)
class SquareTest {
    /** What the public operations answer. A pair is a refusal. */
    private class Public(val base: FakeService = FakeService()) : Transport {
        val answers = mutableMapOf<String, (JsonObject) -> Any?>()
        val asked = mutableListOf<Pair<String, JsonObject>>()
        fun asked(operation: String) = asked.filter { it.first == operation }.map { it.second }

        override suspend fun send(message: Transport.Message): Transport.Reply {
            val operation = message.url.substringAfterLast('/')
            val answer = answers[operation] ?: return base.send(message)
            val input = json.parseToJsonElement(message.body) as JsonObject
            asked += operation to input
            return when (val value = answer(input)) {
                is Kind -> throw ReadingProblem(value)
                is Pair<*, *> -> Transport.Reply(value.first as Int, jsonOf(mapOf("error" to value.second)).toString())
                else -> Transport.Reply(200, jsonOf(value).toString())
            }
        }
    }

    private val service = Public().also {
        it.base.state = "allowed"
        it.base.abilities = mapOf("publicSources" to true, "publicMarks" to true, "publicationHistory" to true, "publicationPictures" to true, "publicationLayout" to true)
        it.answers["publication_history"] = { mapOf("items" to listOf(post("p1", 3, nickname = "旧昵称"))) }
        it.answers["publication_list"] = { mapOf("items" to emptyList<Any>()) }
    }

    private fun TestScope.square(): Square {
        val session = makeSession(service)
        session.pair()
        until("connected") { session.connection.value != null }
        return session.connection.value!!.square!!
    }

    private fun post(id: String, seq: Int, nickname: String = "甲", withdrawn: Int = 0) =
        mapOf("id" to id, "kind" to "clip", "title" to "标题", "text" to "正文", "nickname" to nickname, "created" to 9, "withdrawn" to withdrawn, "seq" to seq)

    @Test fun onlyACloudHasASquare() = runTest {
        val session = connect(FakeService())
        assertNull(session.connection.value!!.square)
    }

    @Test fun pagesFollowEachOtherAndOldAnswersAreDropped() = runTest {
        val square = square()
        service.answers["publication_list"] = { if ("before" in it) mapOf("items" to listOf(post("a", 5))) else mapOf("items" to listOf(post("c", 9), post("b", 7)), "next" to 7) }
        square.posts.reload()
        assertTrue(square.posts.state.value.hasMore)
        square.posts.more()
        assertEquals(listOf("c", "b", "a"), square.posts.state.value.items.map { it.id })
        assertFalse(square.posts.state.value.hasMore)
        // One that was withdrawn has no place on the square, so such an answer is not believed.
        service.answers["publication_list"] = { mapOf("items" to listOf(post("c", 9, withdrawn = 1))) }
        square.posts.reload()
        assertTrue(square.posts.state.value.problem != null)
        assertEquals(3, square.posts.state.value.items.size)
        // The rights are gone, and so is what they gave.
        service.answers["publication_list"] = { 403 to "read_only" }
        square.posts.reload()
        assertEquals(0, square.posts.state.value.items.size)
    }

    @Test fun suggestionsAreCheckedFirst() = runTest {
        val square = square()
        service.answers["public_suggest"] = { mapOf("listed" to "s1") }
        service.answers["public_sources"] = { mapOf("sources" to emptyList<Any>()) }
        for ((name, address, note) in listOf(Triple("", "https://a.example/feed", ""), Triple("名", "http://a.example/feed", ""), Triple("名", "https://a.example/#x", ""), Triple("名", "https://a.example/feed", "两\n行")))
            assertFalse(square.suggest(name, "info", address, note).isDone)
        assertEquals(0, service.asked("public_suggest").size)
        assertTrue(square.suggest(" 名 ", "info", "https://a.example/feed ", "").let { it.isDone && it.words.contains("已有") })
        service.answers["public_suggest"] = { 429 to "suggestion_limit" }
        assertTrue(square.suggest("名", "info", "https://a.example/feed", "").words.contains("20条"))
    }

    @Test fun aFoldedTextBeginsWithItsWords() =
        assertEquals("引言\n题目\n重点，见 站点", PublicPictures.beginning("> 引言\n\n［图片 1］\n\n## 题目\n\n**重点**，见 [站点](https://a.example)", 1, 400))

    @Test fun bothPictureMarkersUseTheSameNumber() {
        for (mark in listOf("［图片 12］", "［图片12］")) {
            assertEquals(setOf(12), PublicPictures.numbers(mark))
            assertEquals("［图片 1］", PublicPictures.renumbered(mark, listOf(11)))
        }
    }

    @Test fun picturesKeepTheirPlaces() {
        val text = "一\n\n［图片 1］\n\n二\n\n［图片 2］\n\n三 ［图片 9］"
        assertEquals("一\n\n二\n\n［图片 1］\n\n三", PublicPictures.renumbered(text, listOf(1)))
        val parts = PublicPictures.parts("一\n\n［图片 2］\n\n二 ［图片 7］", 2)
        assertEquals(listOf("一", 1, "二 ［图片 7］", 0), parts.map { when (it) { is PublicPictures.Part.Words -> it.text; is PublicPictures.Part.Picture -> it.number } })
    }

    private fun prepare() {
        service.answers["publication_prepare"] = { mapOf("title" to "文章", "text" to "一\n\n［图片 1］\n\n二\n\n［图片 2］", "url" to "https://a.example/1", "rev" to 4, "notes" to 2, "images" to 0, "localPaths" to false,
                                                          "pictures" to listOf(mapOf("name" to "a.png"), mapOf("name" to "b.png"))) }
        service.answers["publication_picture"] = { if (it.getValue("name").jsonPrimitive.content == "b.png") 415 to "unsupported" else mapOf("data" to Base64.getEncoder().encodeToString(byteArrayOf(1))) }
        service.answers["publication_publish"] = { mapOf("id" to "new", "withdrawn" to 0) }
    }

    private fun TestScope.prepared(square: Square): PublicDraft {
        prepare()
        square.draft.recommend("doc")
        until("copy") { square.draft.state.value.let { !it.loading && it.pictures.all { one -> one.data != null || one.problem != null } } }
        return square.draft
    }

    @Test fun recommendsWhatWasSeen() = runTest {
        val square = square()
        val draft = prepared(square)
        val now = draft.state.value
        assertEquals("旧昵称", now.nickname)
        assertEquals(2, now.removed)
        // The picture that nobody can get is left out with its place.
        assertEquals("一\n\n［图片 1］\n\n二", now.published)
        // Nothing goes out before the whole was shown.
        draft.publish()
        assertEquals(0, service.asked("publication_publish").size)
        draft.setNickname("")
        draft.preview()
        assertFalse(draft.state.value.previews)
        draft.setNickname("甲")
        draft.preview()
        draft.setText("别的")
        draft.publish()
        val sent = service.asked("publication_publish").single()
        assertEquals("一\n\n［图片 1］\n\n二", sent.getValue("text").jsonPrimitive.content)
        assertEquals(listOf("a.png"), sent.getValue("pictures").jsonArray.map { it.jsonPrimitive.content })
        assertTrue(draft.state.value.isPublished)
        assertFalse(draft.isOpen)
    }

    @Test fun aLostAnswerRepeatsTheSameRequest() = runTest {
        val draft = prepared(square())
        draft.preview()
        service.answers["publication_publish"] = { Kind.LOST }
        draft.publish()
        assertTrue(draft.state.value.let { it.isSent && it.problem!!.contains("不会重复") })
        // It may be public already, so it cannot turn into something else.
        draft.edit()
        assertTrue(draft.state.value.previews)
        service.answers["publication_publish"] = { mapOf("id" to "new", "withdrawn" to 0) }
        draft.publish()
        val (one, two) = service.asked("publication_publish")
        assertEquals(one, two)
        assertTrue(draft.state.value.isPublished)
    }

    @Test fun aRefusalOpensTheTextAgain() = runTest {
        val draft = prepared(square())
        draft.preview()
        service.answers["publication_publish"] = { 409 to "nickname_taken" }
        draft.publish()
        assertTrue(draft.state.value.let { !it.previews && !it.isSent && it.problem!!.contains("昵称") })
        draft.setNickname("乙")
        draft.preview()
        service.answers["publication_publish"] = { 409 to "revision_conflict" }
        draft.publish()
        val (one, two) = service.asked("publication_publish")
        assertNotEquals(one["request"], two["request"])
        assertTrue(draft.state.value.let { it.pictures.isEmpty() && !it.published.contains("图片") })
        draft.preview()
        draft.publish()
        assertFalse("source" in service.asked("publication_publish").last())
    }

    @Test fun aHighlightIsFoundAgainByItsWords() = runTest {
        val square = square()
        service.base.documents["doc"] = document("doc", "第一段\n\n有 **重点** 的一段\n\n第三段", rev = 6)
        service.answers["publication_prepare"] = { mapOf("title" to "文章", "quote" to "有重点的一段", "listed" to true) }
        service.answers["publication_publish"] = { mapOf("id" to "new", "withdrawn" to 0) }
        val key = ShelfItem.Key(ResourceKind.DOC, "doc")
        assertTrue(square.draft.annotate(key, "没有这一段", "")!!.contains("找不到"))
        assertNull(square.draft.annotate(key, "有 **重点** 的一段", "同意"))
        until("quote") { !square.draft.state.value.loading }
        assertEquals("> 有重点的一段\n\n同意", square.draft.state.value.text)
        square.draft.preview()
        square.draft.publish()
        val anchor = service.asked("publication_publish").single().getValue("anchor") as JsonObject
        assertEquals(listOf("1", "6"), listOf("paragraph", "rev").map { anchor.getValue(it).jsonPrimitive.content })
    }

    @Test fun publicMarksStandBesideTheirParagraphs() = runTest {
        val square = square()
        service.base.documents["doc"] = document("doc", "第一段\n\n第二段")
        var counting = false
        service.answers["public_marks"] = { mapOf("listed" to true, "counting" to counting, "counts" to listOf(mapOf("paragraph" to 1, "count" to 3)),
            "notes" to listOf(mapOf("id" to "n", "text" to "> 第一段\n\n好", "nickname" to "甲", "created" to 1, "paragraph" to 0))) }
        service.answers["public_count"] = { counting = true; mapOf("listed" to true, "counting" to true) }
        val key = ShelfItem.Key(ResourceKind.DOC, "doc")
        val about = square.about(key).about!!
        assertEquals(listOf("第一段" to 0, "第二段" to 3), about.passages.map { it.words to it.count })
        assertEquals("好", about.passages[0].notes.single().remark)
        assertTrue(square.count(key, true).about!!.marks.counting)
        // A place that the text does not have.
        service.answers["public_marks"] = { mapOf("listed" to true, "counting" to false, "counts" to listOf(mapOf("paragraph" to 7, "count" to 3))) }
        assertNull(square.about(key).about)
    }

    @Test fun withdrawing() = runTest {
        val square = square()
        square.own.reload()
        val post = square.own.state.value.items.single()
        service.answers["publication_withdraw"] = { Kind.LOST }
        assertTrue(square.withdraw(post)!!.contains("核对"))
        assertEquals(0L, square.own.state.value.items.single().withdrawn)
        service.answers["publication_withdraw"] = { mapOf("id" to "p1", "withdrawn" to 8) }
        assertNull(square.withdraw(post))
        assertTrue(square.own.state.value.items.single().withdrawn > 0)
    }
}
