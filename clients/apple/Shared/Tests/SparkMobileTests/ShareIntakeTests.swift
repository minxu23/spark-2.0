import Foundation
import Testing
import UniformTypeIdentifiers
@testable import SparkMobile

struct ShareIntakeTests {
    @Test func aMissingTitleIsMadeFromWhatCame() {
        var web = ShareIntake()
        web.address = "https://example.com/a"
        web.settle()
        #expect(web.title == "example.com/a" && web.text.isEmpty)
        var long = ShareIntake()
        long.title = String(repeating: "长", count: 130)
        long.settle()
        #expect(long.title.count == 60 && long.text.count == 130)
    }

    @Test func nothingIsMadeFromNothing() {
        var empty = ShareIntake()
        empty.settle()
        #expect(empty.isEmpty)
        var refused = ShareIntake()
        refused.title = "文件"
        refused.refused = 1
        refused.settle()
        #expect(refused.isEmpty)
        var alone = ShareIntake()
        alone.title = "只有一句话"
        alone.settle()
        #expect(alone.text == "只有一句话")
    }

    @MainActor @Test func aFileWithoutAnEndingInItsNameIsStillKept() async {
        for name in [nil, "图", "截屏 下午3.04"] {
            let provider = NSItemProvider()
            provider.registerFileRepresentation(for: .png) { done in
                let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
                try? Data([1, 2, 3]).write(to: url)
                done(url, false, nil)
                return nil
            }
            provider.suggestedName = name
            let item = NSExtensionItem()
            item.attachments = [provider]
            let intake = await ShareIntake.read([item], keeps: { $0.lowercased().hasSuffix(".png") })
            #expect(intake.refused == 0 && intake.files.count == 1)
            #expect(intake.files.first?.name.hasSuffix(".png") == true)
        }
    }

    @Test func onlyAPDFAloneIsAPaper() {
        var intake = ShareIntake()
        intake.files = [("a.PDF", Data())]
        #expect(intake.isPaper)
        intake.text = "字"
        #expect(!intake.isPaper)
    }

    @Test func whatIsSharedIsAClippingInTheLibrary() throws {
        let folder = InboxFolder(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "Inbox"))
        #expect(try folder.add(title: "a", text: "b", shared: true).shared == true)
        #expect(try folder.add(title: "a", text: "b").shared == nil)
    }
}
