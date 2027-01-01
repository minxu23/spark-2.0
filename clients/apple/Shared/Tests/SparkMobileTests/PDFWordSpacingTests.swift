import Foundation
import PDFKit
import Testing
@testable import SparkMobile

// Keep PDF reads in the same serialized suite as the timeout and cancellation tests.
extension SitePageTests {
    /// A positioning adjustment in thousandths of an em, with no space in the text stream.
    /// On PDFKit versions that already supply the spaces, this also guards against doubling.
    private static func positionedPDF(_ operation: String) -> Data {
        let stream = "BT /F1 12 Tf 72 700 Td \(operation) ET"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream"
        ]
        var pdf = "%PDF-1.4\n", offsets = [Int]()
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let table = pdf.utf8.count
        pdf += "xref\n0 6\n0000000000 65535 f \n"
        for offset in offsets { pdf += String(format: "%010d 00000 n \n", Int32(offset)) }
        pdf += "trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n\(table)\n%%EOF\n"
        return Data(pdf.utf8)
    }

    @Test func pdfFullTextRestoresPositionedWordsWithoutChangingTheAttachment() async throws {
        let data = Self.positionedPDF("[(Many) -110 (words) -110 (joined) -110 (without) -110 (spaces.)] TJ")
        let page = try await Paper.page(of: data, at: URL(string: "https://example.org/paper.pdf")!) { _ in
            Issue.record("Unexpected network request")
            throw URLError(.badURL)
        }
        #expect(page.text == "Many words joined without spaces.")
        #expect(page.files.first?.data == data)
    }

    @Test func pdfSingleLetterCanHaveTwoMeasuredGaps() throws {
        let data = Self.positionedPDF("[(This) -110 (is) -110 (a) -110 (test) -110 (with) -110 (many) -110 (words.)] TJ")
        let document = try #require(PDFDocument(data: data))
        let page = try #require(document.page(at: 0))
        #expect(try PDFWordSpacing.text(on: page, cancelled: { false }) == "This is a test with many words.")
    }

    @Test func pdfDoesNotSegmentBySpellingOrOrdinaryTracking() throws {
        for operation in [
            "(Manywordsjoinedwithoutspaces.) Tj",
            "(Normal English text, including authentication and longer words.) Tj",
            "[(inter) -30 (nationalization and well-known methods.)] TJ",
            "0.72 Tc (Authentication) Tj",
            "[(self-super) -110 (vised and y=trans) -110 (formation+z)] TJ"
        ] {
            let document = try #require(PDFDocument(data: Self.positionedPDF(operation)))
            let page = try #require(document.page(at: 0))
            let original = try #require(page.string)
            #expect(try PDFWordSpacing.text(on: page, cancelled: { false }) == original)
        }
    }

    @Test func pdfExplicitGapsUseUTF16AndStayWithinTheLine() throws {
        let prefix = "📑 中文 ﬁ e\u{301}  "
        let input = prefix + "Manywordsjoined  well-known  x_i=ab+cd\n"
        let gaps = [prefix.utf16.count + 4, prefix.utf16.count + 9]
        func restore(_ separation: CGFloat, shift: CGFloat = 0) throws -> String {
            try PDFWordSpacing.restore(input, bounds: { index in
                let step = CGFloat(gaps.count(where: { $0 <= index }))
                return CGRect(x: CGFloat(index) * 5 + step * separation, y: shift * step, width: 5, height: 10)
            }, fontText: { nil }, cancelled: { false })
        }
        #expect(try restore(3) == prefix + "Many words joined  well-known  x_i=ab+cd\n")
        #expect(try restore(0) == input)
        #expect(try restore(1) == input)
        #expect(try restore(30) == input)
        #expect(try restore(3, shift: 8) == input)
        #expect(try PDFWordSpacing.restore(input, bounds: { _ in .null }, fontText: { nil }, cancelled: { false }) == input)
        #expect(throws: CancellationError.self) {
            try PDFWordSpacing.restore(input, bounds: { _ in .zero }, fontText: { nil }, cancelled: { true })
        }
    }
}
