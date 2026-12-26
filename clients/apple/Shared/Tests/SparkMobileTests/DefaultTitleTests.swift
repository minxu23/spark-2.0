import Testing
@testable import SparkMobile

struct DefaultTitleTests {
    @Test func aNoteTakesItsFirstLine() {
        #expect(DefaultTitle.note("\n  \n## **电网**排队==很长==[^note-1]\n第二行") == "电网排队很长")
        #expect(DefaultTitle.note(String(repeating: "长", count: 40)).count == 30)
        #expect(DefaultTitle.note("  \n") == "")
        #expect(DefaultTitle.note("---\n#\n正文") == "正文")
    }

    @Test func aLinkTakesItsHostAndPath() {
        #expect(DefaultTitle.link("https://www.Example.com/blog/post%20one/?a=1#b") == "example.com/blog/post one")
        #expect(DefaultTitle.link("https://example.com/") == "example.com")
        #expect(DefaultTitle.link("不是网址") == nil)
        #expect(DefaultTitle.standsFor("https://www.example.com/a", "www.example.com"))
        #expect(DefaultTitle.standsFor("https://www.example.com/a", "example.com/a"))
        #expect(!DefaultTitle.standsFor("https://www.example.com/a", "我写的标题"))
    }
}
