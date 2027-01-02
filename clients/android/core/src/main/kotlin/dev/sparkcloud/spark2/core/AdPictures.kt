package dev.sparkcloud.spark2.core

internal object AdPictures {
    val networks = listOf(
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "adnxs.com", "adsrvr.org",
        "amazon-adsystem.com", "criteo.com", "criteo.net", "taboola.com", "outbrain.com"
    )
    private val banners = setOf(
        300 to 250, 336 to 280, 728 to 90, 970 to 90, 970 to 250,
        320 to 50, 320 to 100, 160 to 600, 300 to 600, 468 to 60
    )
    private val destination = Regex("""\]\(<?(https?://[^)\s>]+)""")
    private val campaign = Regex("""[?&]utm_(?:campaign|medium)=""")

    private fun site(host: String) = host.split('.').takeLast(2)

    private fun isNetwork(address: String): Boolean {
        val domain = ArticleBlock.host(address.trim('<', '>')) ?: return false
        return networks.any { domain == it || domain.endsWith(".$it") }
    }

    fun places(text: String, page: String?, pictures: Map<String, PictureFitter.Answer>,
               references: List<PictureRemoval.Reference> = PictureRemoval.references(text), largeQrCodes: (String) -> List<String>): Set<String> {
        if (references.isEmpty()) return emptySet()
        val lines = text.split('\n')
        val host = page?.let { ArticleBlock.host(it) }
        val home = host?.let(::site)
        fun leadsAway(line: String) = home != null && destination.findAll(line).any {
            val url = it.groupValues[1]
            val away = ArticleBlock.host(url) ?: return@any false
            campaign.containsMatchIn(url) && site(away) != home
        }

        val found = mutableSetOf<String>()
        for (reference in references) {
            val target = reference.target
            val whole = text.substring(reference.range)
            val link = if (whole.startsWith('[')) whole.substringAfterLast(")](", "").dropLast(1) else ""
            if (isNetwork(PictureRemoval.plain(target)) || isNetwork(link)) {
                found += target
                continue
            }
            val size = (pictures[target] as? PictureFitter.Answer.Picture)?.originalSize ?: continue
            if (size in banners && (leadsAway("]($link)") ||
                    lines.subList(reference.line + 1, lines.size).asSequence().filterNot { it.isBlank() }.take(4).any(::leadsAway))) {
                found += target
            } else if (host in WeChatPage.hosts && reference.line * 10 >= lines.size * 9 &&
                size.first.toLong() * size.second <= 20_000_000 && largeQrCodes(target).any {
                    it.startsWith("http://weixin.qq.com/r/") || it.startsWith("https://u.wechat.com/")
                }) {
                found += target
            }
        }
        return found
    }
}
