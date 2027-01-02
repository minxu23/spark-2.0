import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SparkMobile

/// Everything here is made up.
struct AdPictureTests {
    private func picture(_ image: CIImage) -> Data {
        let context = CIContext(), data = NSMutableData()
        let drawn = context.createCGImage(image, from: image.extent)!
        let out = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(out, drawn, nil)
        CGImageDestinationFinalize(out)
        return data as Data
    }

    private func blank(_ width: Int, _ height: Int) -> Data {
        picture(CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: width, height: height)))
    }

    private func code(_ words: String) -> Data {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(words.utf8)
        return picture(filter.outputImage!.transformed(by: .init(scaleX: 10, y: 10)))
    }

    private let page = URL(string: "https://news.example.com/a")!

    @MainActor @Test func anArticleOfTheLibraryGoesToThePhoneAsItStands() async {
        let banner = blank(300, 250)
        var article = PhoneCopy.Article()
        (article.key, article.title, article.link) = ("k", "题", "https://news.example.com/a")
        article.body = "正文。\n\n![](https://tpc.googlesyndication.com/x.png)"
        let done = await article.illustrated(load: { .init(banner, $0.url!) })
        #expect(done.stored == 1)
    }

    @Test func aBannerGoesOnlyWithAPaidOfferBesideIt() {
        let banner = blank(300, 250)
        let offered = "正文。\n\n![](a.png)\n\n活动名称\n\n[报名](https://event.other.example.org/?utm_campaign=x)\n"
        #expect(AdPictures.places(in: offered, of: page) { _ in banner } == ["a.png"])
        #expect(AdPictures.places(in: "正文。\n\n![](a.png)\n\n图说。", of: page) { _ in banner }.isEmpty)
        #expect(AdPictures.places(in: offered, of: page) { _ in blank(301, 250) }.isEmpty)
        #expect(AdPictures.places(in: offered.replacing("event.other.example.org", with: "www.example.com"), of: page) { _ in banner }.isEmpty)
    }

    @Test func aPictureOfAnAdvertisingNetworkGoes() {
        let text = "![](https://tpc.googlesyndication.com/x.png)\n\n[![](b.png)](https://ad.doubleclick.net/c)\n\n![](https://example.com/chart.png)"
        #expect(AdPictures.places(in: text, of: page) { _ in nil } == ["https://tpc.googlesyndication.com/x.png", "b.png"])
    }

    @Test func aFollowCodeAtTheEndOfAWeChatArticleGoes() {
        let account = URL(string: "https://mp.weixin.qq.com/s/made-up")!
        let follow = code("http://weixin.qq.com/r/made-up"), other = code("https://example.com/paper")
        let text = String(repeating: "一段正文。\n\n", count: 20) + "![](q.png)"
        #expect(AdPictures.places(in: text, of: account) { _ in follow } == ["q.png"])
        #expect(AdPictures.places(in: text, of: account) { _ in other }.isEmpty)
        #expect(AdPictures.places(in: "![](q.png)\n\n" + text.replacing("![](q.png)", with: ""), of: account) { _ in follow }.isEmpty)
        #expect(AdPictures.places(in: text, of: page) { _ in follow }.isEmpty)
    }
}
