import PDFKit
import Testing
@testable import SparkMac

@MainActor struct PDFIsolationTests {
    @Test func closingOldPDFCannotChangeAnotherLibrary() throws {
        let path = "论文/同名.pdf"
        let a = try LibraryLocation(WorkflowTests().root())
        let b = try LibraryLocation(WorkflowTests().root())
        let asset = LibraryAsset(path: path, mime: "application/pdf", location: a, inode: 100)
        let doc = PDFDocument()
        for page in 0..<4 { doc.insert(PDFPage(), at: page) }
        let old = PDFItem(asset: asset, document: doc)
        for (location, inode, expected) in [(a, UInt64(100), 3), (b, 100, 1), (a, 101, 1)] {
            let local = LocalLibrary(location: location, articles: [], skipped: 0, assets: [path:inode])
            let ws = Workspace(local: local, defaults: UserDefaults(suiteName: testSuite(UUID().uuidString)))
            ws.journal?.savePage(path, 1)
            old.savePage(3, in: ws)
            #expect(ws.journal?.page(path) == expected)
        }
    }
}
