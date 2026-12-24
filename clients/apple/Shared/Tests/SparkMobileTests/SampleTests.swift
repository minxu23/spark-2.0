import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// The samples in `contracts/formats/mobile-samples.json`, which the Android app has to pass too.
@Suite struct SampleTests {
    private struct Samples: Decodable {
        struct Link: Decodable {
            enum Result: Decodable, Equatable {
                case problem(String), found(service: String, at: [String], cert: String?)
                private struct Found: Decodable { let service: String; let at: [String]; let cert: String? }
                init(from decoder: any Decoder) throws {
                    if let name = try? decoder.singleValueContainer().decode(String.self) { self = .problem(name); return }
                    let found = try Found(from: decoder)
                    self = .found(service: found.service, at: found.at, cert: found.cert)
                }
            }
            let text: String, result: Result
        }
        struct Paragraphs: Decodable { let text: String, paragraphs: [String] }
        struct Blocks: Decodable { let text: String, title: String?, blocks: [Block] }
        struct Block: Decodable, Equatable {
            let paragraph: Int, kind: String
            var text: String?, level: Int?, marker: String?, depth: Int?, blocks: [Block]?
            var header: [String]?, rows: [[String]]?, alt: String?, source: String?, label: String?

            init(_ block: ArticleBlock) {
                paragraph = block.paragraph
                switch block.kind {
                case .heading(let level, let text): (kind, self.level, self.text) = ("heading", level, text)
                case .paragraph(let text): (kind, self.text) = ("paragraph", text)
                case .item(let text, let marker, let depth): (kind, self.text, self.marker, self.depth) = ("item", text, marker, depth)
                case .quote(let inner): (kind, blocks) = ("quote", inner.map(Block.init))
                case .code(let text): (kind, self.text) = ("code", text)
                case .table(let header, let rows): (kind, self.header, self.rows) = ("table", header, rows)
                case .image(let alt, let source): (kind, self.alt, self.source) = ("image", alt, source)
                case .rule: kind = "rule"
                case .formula(let tex): (kind, self.text) = ("formula", tex)
                case .footnote(let label, let text): (kind, self.label, self.text) = ("footnote", label, text)
                }
            }
        }
        struct Inline: Decodable {
            struct Span: Decodable, Hashable { let style, text: String; var address: String? }
            let source, text: String, spans: [Span]
        }
        struct Attachment: Decodable { let source: String, name: String? }

        struct Mark: Decodable { let text: String, paragraph: Int, start: Int, end: Int, quote: String }

        let marks: [Mark]
        let links: [Link], paragraphs: [Paragraphs], blocks: [Blocks], inline: [Inline], attachments: [Attachment]
    }

    private let samples: Samples

    init() throws {
        let root = URL(filePath: #filePath).pathComponents.dropLast(6).joined(separator: "/")
        samples = try JSONDecoder().decode(Samples.self, from: Data(contentsOf: URL(filePath: root + "/contracts/formats/mobile-samples.json")))
    }

    @Test func links() {
        for sample in samples.links {
            let result: Samples.Link.Result
            do {
                let link = try PairingLink(sample.text)
                result = .found(service: link.service.rawValue, at: link.route.addresses.map(\.absoluteString), cert: link.route.certificate)
            } catch {
                result = .problem("\(error)")
            }
            #expect(result == sample.result, "\(sample.text)")
        }
    }

    @Test func paragraphs() {
        for sample in samples.paragraphs { #expect(SparkText.paragraphs(sample.text) == sample.paragraphs) }
    }

    @Test func blocks() {
        for sample in samples.blocks {
            let blocks = sample.title.map { ArticleBlock.parse(sample.text, title: $0) } ?? ArticleBlock.parse(sample.text)
            #expect(blocks.map(Samples.Block.init) == sample.blocks, "\(sample.text)")
        }
    }

    @Test func inlineStyles() {
        for sample in samples.inline {
            let text = ArticleText.inline(sample.source)
            #expect(String(text.characters) == sample.text)
            var spans = Set<Samples.Inline.Span>()
            for run in text.runs {
                let words = String(text[run.range].characters), intent = run.inlinePresentationIntent ?? []
                if intent.contains(.stronglyEmphasized) { spans.insert(.init(style: "bold", text: words)) }
                if intent.contains(.emphasized) { spans.insert(.init(style: "italic", text: words)) }
                if intent.contains(.strikethrough) { spans.insert(.init(style: "strike", text: words)) }
                if intent.contains(.code) { spans.insert(.init(style: "code", text: words)) }
                if run[HighlightAttribute.self] == true { spans.insert(.init(style: "highlight", text: words)) }
                if run[FormulaAttribute.self] != nil { spans.insert(.init(style: "formula", text: words)) }
                if run[FootnoteAttribute.self] == words { spans.insert(.init(style: "footnote", text: words)) }
                if let link = run.link { spans.insert(.init(style: "link", text: words, address: link.absoluteString)) }
            }
            #expect(spans == Set(sample.spans), "\(sample.source)")
        }
    }

    /// The service tells where a mark stands after an edit. The phone has to name the same place before it.
    @Test func marks() {
        for sample in samples.marks {
            let texts = SparkText.paragraphs(sample.text)
            #expect(UnicodeScalarRange(start: sample.start, end: sample.end)?.slice(in: texts[sample.paragraph]) == sample.quote, "\(sample.text)")
            let shown = Passage.all(in: ArticleBlock.parse(texts[sample.paragraph])).map(\.source)
            let map = SourceMap(paragraph: texts[sample.paragraph], texts: shown), found = map?.shown(sample.start..<sample.end).first
            #expect(found.flatMap { map?.source(leaf: $0.leaf, $0.range)?.range } == sample.start..<sample.end, "\(sample.text)")
        }
    }

    @Test func attachments() {
        for sample in samples.attachments { #expect(ArticleBlock.attachment(sample.source) == sample.name) }
    }
}
