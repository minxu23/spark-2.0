import SparkCore
import SparkMobile
import XCTest
@testable import SparkMac

/// The `==` of a WeChat address is no highlight.
final class AddressSignsTests: XCTestCase {
    private let two = "前[一](https://mp.weixin.qq.com/s?__biz=MzA3==&mid=1)不过，[二](https://mp.weixin.qq.com/s?__biz=MzA3==&mid=2)后"

    func testAddressesMakeNoHighlight() {
        XCTAssertTrue(ReviewExtract.parse(two).isEmpty)
        XCTAssertEqual(AddressSigns.shown(AddressSigns.hidden(two)), two)
        XCTAssertFalse(String(ArticleText.inline(two).characters).contains("mid="))
    }

    func testRealHighlightsAroundAddressesStay() {
        XCTAssertEqual(ReviewExtract.parse(two + "，==见[三](https://a.com/?x==&y=1)处==").map(\.text), ["见[三](https://a.com/?x==&y=1)处"])
        XCTAssertEqual(ReviewExtract.parse("==高亮 https://a.com== 尾").map(\.text), ["高亮 https://a.com"])
    }
}

/// Highlights neither begin nor end with a blank, so two comparisons in a line of code are none.
final class MarkEdgesTests: XCTestCase {
    func testComparisonsAreNoHighlight() {
        let line = "if (a == NULL) return; if (b == NULL) break; ==划线==和==a=b=="
        XCTAssertEqual(ReviewExtract.parse(line).map(\.text), ["划线", "a=b"])
        XCTAssertEqual(ReviewExtract.parse("==字==").map(\.text), ["字"])
    }
}
