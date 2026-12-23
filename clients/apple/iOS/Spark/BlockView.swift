import ImageIO
import SparkCore
import SparkMobile
import SwiftUI

/// One block of an article: 19 points with a line height of 1.88. iOS has no Chinese serif, so 20A reads in the system type.
struct BlockView: View {
    let block: ArticleBlock
    let page: ReaderPage
    var quoted = false
    /// Nothing follows inside the quote, whose own gap comes next.
    var last = false
    @ScaledMetric(relativeTo: .body) private var size = 19.0

    var body: some View {
        switch block.kind {
        case .heading(let level, let text):
            words(text, scale: level <= 2 ? 1.21 : 1.08, weight: .semibold, tight: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, size * (level <= 2 ? 1.5 : 1.1)).padding(.bottom, size * 0.5)
        case .paragraph(let text):
            words(text).padding(.bottom, gap)
        case .item(let text, let marker, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: marker).font(.system(size: size)).foregroundStyle(Color(.muted)).monospacedDigit()
                words(text)
            }
            .accessibilityElement(children: .combine)
            .padding(.leading, Double(depth) * size * 1.2).padding(.bottom, gap * 0.6)
        case .quote(let blocks):
            VStack(alignment: .leading, spacing: 0) {
                ForEach(blocks) { AnyView(BlockView(block: $0, page: page, quoted: true, last: $0.id == blocks.last?.id)) }
            }
            .padding(.leading, 14)
            .overlay(alignment: .leading) { Rectangle().fill(Color(.rule)).frame(width: 2) }
            .padding(.bottom, gap)
        case .code(let text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(verbatim: text).font(.system(size: size * 0.78, design: .monospaced)).textSelection(.enabled).padding(12)
            }
            .background(Color(.side), in: RoundedRectangle(cornerRadius: 8))
            .foregroundStyle(Color(.ink))
            .padding(.bottom, gap)
        case .table(let header, let rows):
            TableView(header: header, rows: rows, size: size).padding(.bottom, gap)
        case .image(let alt, let source):
            PictureView(alt: alt, source: source, page: page).padding(.bottom, gap)
        case .rule:
            Rectangle().fill(Color(.rule)).frame(height: 1).padding(.vertical, gap)
        }
    }

    private var gap: Double { last ? 0 : size * 1.2 }

    private func words(_ text: String, scale: Double = 1, weight: Font.Weight = .regular, tight: Bool = false) -> some View {
        Text(ArticleText.styled(text))
            .font(.system(size: size * scale, weight: weight))
            .lineSpacing(size * (tight ? 0.25 : 0.6))
            .foregroundStyle(Color(quoted ? .muted : .ink))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A row becomes a card, because the cells of a report are often whole paragraphs.
private struct TableView: View {
    let header: [String]
    let rows: [[String]]
    let size: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                VStack(alignment: .leading, spacing: size * 0.6) {
                    ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                        if !cell.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                if column < header.count, !header[column].isEmpty {
                                    Text(ArticleText.styled(header[column])).font(.meta).foregroundStyle(Color(.muted))
                                }
                                Text(ArticleText.styled(cell))
                                    .font(.system(size: size * 0.9, weight: column == 0 ? .semibold : .regular))
                                    .lineSpacing(size * 0.35)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, size * 0.8)
                .overlay(alignment: .top) { if index > 0 { Rectangle().fill(Color(.rule)).frame(height: 1) } }
            }
        }
        .foregroundStyle(Color(.ink))
        .textSelection(.enabled)
        .padding(.horizontal, 16)
        .background(Color(.side), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct PictureView: View {
    let alt: String
    let source: String
    let page: ReaderPage
    @State private var picture: UIImage?
    @State private var damaged = false

    var body: some View {
        Group {
            if let address = ArticleBlock.webAddress(source) {
                // Loading it here would tell another site what is being read.
                Link("图片：\(alt.isEmpty ? address.host() ?? "外部图片" : alt)（在浏览器打开）", destination: address)
                    .font(.callout).frame(minHeight: 44)
            } else if let picture {
                Image(uiImage: picture).resizable().scaledToFit()
                    .frame(maxWidth: picture.size.width)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(alt.isEmpty ? "图片" : alt)
            } else if page.pictures == .failed {
                Note(text: "图片没有取到。", action: ("重试", { Task { await page.loadPictures() } }))
            } else if damaged || page.pictures == .ready && data == nil {
                Note(text: "这张图片缺失或已损坏\(alt.isEmpty ? "。" : "：\(alt)")")
            } else {
                // Also while decoding: a view without content would never start its task.
                RoundedRectangle(cornerRadius: 6).fill(Color(.side)).frame(height: 160).overlay { ProgressView() }
                    .accessibilityLabel("正在读取图片")
            }
        }
        .task(id: page.pictures) {
            guard page.pictures == .ready, picture == nil, let data else { return }
            let decoded = await Task.detached { Self.decode(data) }.value
            picture = decoded.map { UIImage(cgImage: $0, scale: 3, orientation: .up) }
            damaged = decoded == nil
        }
    }

    private var data: Data? { ArticleBlock.attachment(source).flatMap { page.files[$0] } }

    /// A small file can claim to be huge, so decode no more than a screen needs.
    private nonisolated static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 2400]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

extension ArticleText {
    /// `inline` with the colours of highlights and code.
    static func styled(_ source: String) -> AttributedString {
        var text = inline(source)
        for run in text.runs {
            if run[HighlightAttribute.self] == true { text[run.range].backgroundColor = Color(.mark) }
            if run.inlinePresentationIntent?.contains(.code) == true { text[run.range].backgroundColor = Color(.side) }
        }
        return text
    }
}
