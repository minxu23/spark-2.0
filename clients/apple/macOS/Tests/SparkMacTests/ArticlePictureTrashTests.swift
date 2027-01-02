import Foundation
import SparkMobile
import Testing
@testable import SparkMac

/// Everything here is made up.
@MainActor @Suite(.serialized)
struct ArticlePictureTrashTests {
    private func setUp() throws -> (LibraryLocation, String) {
        let location = try LibraryLocation(WorkflowTests().root())
        let text = "# 甲\n\n第一段==重要==。\n\n![](<attachments/ad.png>)\n\n![](<attachments/shared.png>)\n"
        try LibraryWriter.write(location, path: "剪藏/甲.md", text: text)
        try LibraryWriter.write(location, path: "剪藏/乙.md", text: "# 乙\n\n![](<attachments/shared.png>)\n")
        let folder = location.folder.appendingPathComponent("剪藏/attachments")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["ad.png", "shared.png"] { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
        return (location, try LibraryWriter.latest(location, path: "剪藏/甲.md"))
    }

    private func bin(_ location: LibraryLocation) -> (URL) throws -> URL {
        { file in
            let to = location.folder.deletingLastPathComponent().appendingPathComponent("bin-" + UUID().uuidString)
            try FileManager.default.moveItem(at: file, to: to)
            return to
        }
    }

    @Test func thePictureAndItsFileGoAndComeBack() throws {
        let (location, original) = try setUp()
        let removed = try ArticlePictureTrash.remove("attachments/ad.png", path: "剪藏/甲.md", original: original, articleID: "甲",
                                                     location: location, discard: bin(location))
        let file = location.folder.appendingPathComponent("剪藏/attachments/ad.png")
        #expect(!FileManager.default.fileExists(atPath: file.path) && removed.file != nil)
        #expect(!removed.after.contains("ad.png") && removed.after.contains("==重要==") && removed.after.contains("shared.png"))
        #expect(RemovedPictures.own(in: location.folder).count == 1)
        #expect(try ArticlePictureTrash.restore(removed))
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(RemovedPictures.own(in: location.folder).isEmpty)
        #expect(try LibraryWriter.latest(location, path: "剪藏/甲.md") == original)
    }

    @Test func aFileThatAnotherArticleShowsStays() throws {
        let (location, original) = try setUp()
        let removed = try ArticlePictureTrash.remove("attachments/shared.png", path: "剪藏/甲.md", original: original, articleID: "甲",
                                                     location: location, discard: bin(location))
        #expect(removed.file == nil)
        #expect(FileManager.default.fileExists(atPath: location.folder.appendingPathComponent("剪藏/attachments/shared.png").path))
    }

    @Test func aTextThatWasChangedSinceIsLeftAlone() throws {
        let (location, original) = try setUp()
        let removed = try ArticlePictureTrash.remove("attachments/ad.png", path: "剪藏/甲.md", original: original, articleID: "甲",
                                                     location: location, discard: bin(location))
        try LibraryWriter.write(location, path: "剪藏/甲.md", text: removed.after + "\n又写了一句。\n", expected: removed.after)
        #expect(try !ArticlePictureTrash.restore(removed))
    }
}
