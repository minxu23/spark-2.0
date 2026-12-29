import AppKit
import Testing
@testable import SparkMac

struct PaperTitleTests {
    @Test func identifierAndFirstPage() {
        let link = URL(string:"https://arxiv.org/pdf/1706.03762")!
        #expect(PaperTitle.choose("", text:"",url:link) == "1706.03762")
        let page = NSMutableAttributedString()
        for (line,size) in [("arXiv:1706.03762v7",20),("Copyright notice",11),("Attention Is",17),("All You Need",17),("Author name",10),("Affiliation",10),("Email",10)] {
            page.append(NSAttributedString(string:line+"\n",attributes:[.font:NSFont.systemFont(ofSize:CGFloat(size))]))
        }
        #expect(PaperTitle.heading(page) == "Attention Is All You Need")
        #expect(PaperTitle.heading(NSAttributedString(string:"unformatted")) == nil)
    }
}
