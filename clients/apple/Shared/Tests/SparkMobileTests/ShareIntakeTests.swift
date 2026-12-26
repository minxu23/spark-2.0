import Foundation
import Testing
@testable import SparkMobile

struct ShareIntakeTests {
    @Test func aMissingTitleIsMadeFromWhatCame() {
        var web = ShareIntake()
        web.address = "https://example.com/a"
        web.settle()
        #expect(web.title == "example.com" && web.text.isEmpty)
        var long = ShareIntake()
        long.title = String(repeating: "长", count: 130)
        long.settle()
        #expect(long.title.count == 60 && long.text.count == 130)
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
