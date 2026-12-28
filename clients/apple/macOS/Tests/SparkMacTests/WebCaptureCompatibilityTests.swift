import CoreGraphics
import CoreText
import Foundation
import SparkCapture
import SparkMobile
import Testing
@testable import SparkMac

@MainActor struct WebCaptureCompatibilityTests {
    private let address = URL(string: "https://x.com/fixture/status/20")!

    @Test(arguments: [404, 200])
    func xContinuesWithOrdinaryReadingAndKeepsOriginalFailureIfItAlsoFails(status: Int) async throws {
        let load: Subscriptions.Load = { request in
            let url = request.url!
            #expect(url.absoluteString == "https://api.fxtwitter.com/i/status/20")
            return .init(Data((status == 404 ? #"{"code":404,"message":"gone"}"# : #"{"code":200,"tweet":[]}"#).utf8), url)
        }
        let page = try await SparkMac.WebCapture().read(address, load: load, capture: { requested in
            #expect(requested == address)
            return .init(title: "公开贴", markdown: "普通网页的正文。", url: requested)
        })
        #expect(page.markdown == "普通网页的正文。")
        do {
            _ = try await SparkMac.WebCapture().read(address, load: load, capture: { _ in throw URLError(.badServerResponse) })
            Issue.record("Accepted a failed generic read")
        } catch { #expect(error.localizedDescription.contains(status == 404 ? "已经删除" : "读不出来")) }
    }

    @Test func macUsesRedNoteReaderWithTheRequestedNoteID() async throws {
        let id = "0123456789abcdef01234567"
        let url = URL(string: "https://www.xiaohongshu.com/explore/" + id)!
        let fixture = """
        window.__INITIAL_STATE__={"note":{"noteDetailMap":{
          "fedcba9876543210fedcba98":{"note":{"title":"其他笔记","desc":"其他正文"}},
          "\(id)":{"note":{"title":"合成笔记","desc":"合成正文"}}
        }}}
        """
        let page = try await SparkMac.WebCapture().read(url, load: { _ in
            Issue.record("Unexpected network request")
            throw URLError(.unsupportedURL)
        }, capture: { _ in
            Issue.record("RedNote entered generic capture")
            throw URLError(.unsupportedURL)
        }, look: { requested, hosts, script in
            #expect(requested == url && hosts.contains("xiaohongshu.com") && script.contains("__INITIAL_STATE__"))
            return ([fixture, "", "", ""], url)
        })
        #expect(page.title == "合成笔记" && page.markdown == "合成正文")
    }

    @Test(arguments: [false, true])
    func implicitPaperArchivesOriginalPDFThroughCollectionAndSharing(shared: Bool) async throws {
        let cover = URL(string: "https://example.org/research/report")!
        let target = URL(string: "https://example.org/research/download")!
        let pdf = try Self.paperFixture()
        let read: @MainActor (URL) async throws -> SparkMac.WebCapture.ArchivePage = { url in
            try await SparkMac.WebCapture().readForArchive(url, load: { request in
                if request.url == cover {
                    let html = #"<h1>合成论文</h1><a href="download">Read the paper</a>"#
                    return .init(Data(html.utf8), cover)
                }
                #expect(request.url == target)
                let range = request.value(forHTTPHeaderField: "Range")
                #expect(range == nil || range == "bytes=0-1023")
                return .init(range == nil ? pdf : Data(pdf.prefix(1024)), target)
            }, capture: { requested in
                #expect(requested == cover)
                return .init(title: "合成论文", markdown: "封面摘要", url: cover)
            })
        }
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try LibraryLocation(root)
        let workspace = Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(location)), defaults: nil)
        if shared {
            let inbox = InboxFolder(root.appendingPathComponent("SyntheticInbox"))
            inbox.prepare()
            _ = try inbox.add(title: "example.org", address: cover.absoluteString, shared: true)
            await ShareImport.run(workspace, from: inbox, read: read)
            #expect(inbox.load().items.isEmpty)
        } else {
            let jobs = try #require(workspace.jobs)
            jobs.collect(LinkIntake(cover.absoluteString), LinkFiling(), workspace: workspace, approval: nil, read: read)
            await jobs.waitUntilIdle()
        }
        let saved = try #require(workspace.articles.first { $0.title == "合成论文" })
        let document = try #require(saved.documents.first)
        let link = try #require(document.pdf)
        let path = try #require(LibraryAsset.resolve(link, from: document.path))
        #expect(saved.kind == "论文" && document.markdown.contains("Synthetic paper"))
        #expect(saved.originals.values.contains { $0.contains(cover.absoluteString) })
        #expect(try Data(contentsOf: root.appendingPathComponent(path)) == pdf)

        let found = try await read(cover)
        var draft = LibraryTools.Drafts.Capture()
        draft.applyArchivePage(found)
        #expect(draft.kind == "论文" && draft.pdf?.data == pdf && draft.address == cover.absoluteString)
    }

    @Test func shortPageSurvivesAnUnavailablePaperTarget() async throws {
        let cover = URL(string: "https://example.org/research/short")!
        let target = URL(string: "https://example.org/research/missing")!
        let result = try await SparkMac.WebCapture().readForArchive(cover, load: { request in
            if request.url == cover {
                return .init(Data(#"<a href="missing">Read the paper</a>"#.utf8), cover)
            }
            #expect(request.url == target && request.value(forHTTPHeaderField: "Range") == "bytes=0-1023")
            throw CapturePolicy.HTTPFailure(status: 404)
        }, capture: { requested in
            #expect(requested == cover)
            return .init(title: "短文", markdown: "已读取的短正文。", url: cover)
        })
        #expect(result.page.markdown == "已读取的短正文。" && !result.isPaper && result.pdf == nil)
    }

    private static func paperFixture() throws -> Data {
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data))
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let style = [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 12, nil)]
        for line in 0..<4 {
            context.textPosition = CGPoint(x: 50, y: 740 - line * 20)
            let text = NSAttributedString(string: "Synthetic paper contains text for offline reading.", attributes: style)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

}
