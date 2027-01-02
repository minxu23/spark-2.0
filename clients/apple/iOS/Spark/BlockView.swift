import ImageIO
import SparkCore
import SparkMobile
import SwiftUI

/// One block of an article in the type the reader chose.
struct BlockView: View {
    let block: ArticleBlock
    let page: ReaderPage
    /// The draft it stands in. The summary and the text count their blocks alike.
    let section: ReadingSection
    /// The way to this block inside the article, which names the place of a highlight.
    var path = [Int]()
    var quoted = false
    /// Nothing follows inside the quote, whose own gap comes next.
    var last = false
    @Environment(\.look) private var look
    @Environment(Marking.self) private var marking

    private var size: Double { look.size }
    private var place: [Int] { path + [block.id] }

    var body: some View {
        switch block.kind {
        case .heading(let level, let text):
            words(text, .heading(level))
                .padding(.top, size * 0.95 * look.style.paragraphGap).padding(.bottom, size * 0.72)
            if level == 2, text.hasPrefix("第"), text.contains("章"), let map = readingMap {
                Button("返回阅读地图") { page.go(to: section, block: map) }
                    .font(.callout).frame(minHeight: 44)
            }
        case .paragraph(let text):
            words(text).padding(.bottom, gap)
        case .item(let text, let marker, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: marker).font(.system(size: size)).foregroundStyle(Color.tone(.muted)).monospacedDigit()
                    // A dot says nothing, a number does.
                    .accessibilityHidden(marker == "•")
                words(text)
            }
            .padding(.leading, Double(depth) * size * 1.2).padding(.bottom, gap * 0.6)
        case .quote(let blocks):
            // Hundreds of paragraphs at once would hold up the screen.
            Stack(isLazy: blocks.count > 40) {
                ForEach(blocks) { AnyView(BlockView(block: $0, page: page, section: section, path: place, quoted: true, last: $0.id == blocks.last?.id)) }
            }
            .padding(.leading, 14)
            .overlay(alignment: .leading) { Rectangle().fill(Color.tone(.rule)).frame(width: 2) }
            .padding(.bottom, gap)
        case .code(let text): code(text)
        case .table(let header, let rows):
            TableView(header: header, rows: rows, path: place, page: page, section: section).padding(.bottom, gap)
        case .image(let alt, let source):
            if let name = ArticleBlock.attachment(source), !["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "avif", "bmp", "tif", "tiff", "svg", ""].contains(URL(filePath: name).pathExtension.lowercased()) {
                Button { marking.file = .init(name: name) } label: {
                    Label { Text(verbatim: alt.isEmpty ? name : alt).multilineTextAlignment(.leading) } icon: { Image(.report) }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .foregroundStyle(Color.tone(.accent)).padding(.bottom, gap)
            } else {
                PictureView(alt: alt, source: source, page: page).padding(.bottom, gap)
            }
        case .rule:
            Rectangle().fill(Color.tone(.rule)).frame(height: 1).padding(.vertical, gap)
        case .formula(let tex):
            if let drawn = Formulas.shared.drawing(tex, display: true, size: size, color: look.color(.ink)) {
                ScrollView(.horizontal, showsIndicators: false) {
                    Image(uiImage: drawn.image).accessibilityLabel("公式 \(tex)")
                        .containerRelativeFrame(.horizontal, alignment: .center) { width, _ in max(width, drawn.image.size.width) }
                }
                .padding(.bottom, gap)
            } else {
                code(tex)
            }
        case .footnote(let label, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: label).font(.system(size: size * 0.8)).foregroundStyle(Color.tone(.accent))
                words(text, .small)
            }
            .padding(.bottom, gap * 0.6)
        }
    }

    private var readingMap: Int? {
        page.blocks[section]?.first {
            guard $0.id < block.id, case .table(let header, _) = $0.kind else { return false }
            return header == ["章", "主题", "核心张力"]
        }?.id
    }

    private var gap: Double { last ? 0 : size * 1.2 * look.style.paragraphGap }

    private func words(_ text: String, _ role: Words.Role = .body) -> some View {
        Words(source: text, path: place, page: page, section: section, role: role, tone: quoted ? .muted : .ink)
    }

    private func code(_ text: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(verbatim: text).font(.system(size: size * 0.78, design: .monospaced)).textSelection(.enabled).padding(12)
        }
        .background(Color.tone(.side), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .foregroundStyle(Color.tone(.ink))
        .padding(.bottom, gap)
    }
}

/// Below each other, and made only when they come into sight where there are many.
private struct Stack<Content: View>: View {
    let isLazy: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if isLazy { LazyVStack(alignment: .leading, spacing: 0) { content } } else { VStack(alignment: .leading, spacing: 0) { content } }
    }
}

/// A row becomes a card, because the cells of a report are often whole paragraphs.
private struct TableView: View {
    let header: [String]
    let rows: [[String]]
    let path: [Int]
    let page: ReaderPage
    let section: ReadingSection
    @Environment(\.look) private var look

    @State private var showTable = false

    private var isMap: Bool {
        header == ["章", "主题", "核心张力"] && !rows.isEmpty && rows.count <= 40 &&
        rows.allSatisfy { $0.count == 3 } && !rows.indices.contains { index in
            rows[index].indices.contains { column in !page.highlights(at: path + [index, column], in: section).isEmpty }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isMap {
                Button(showTable ? "收起原表" : "查看原表与划线") { showTable.toggle() }
                    .font(.callout).frame(minHeight: 44)
            }
            if isMap && !showTable {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Divider() }
                    let target = ReportMap.destination(row[0], in: page.blocks[section] ?? [])
                    VStack(alignment: .leading, spacing: 4) {
                        Button {
                            if let target { page.go(to: section, block: target) }
                        } label: {
                            HStack {
                                Text(row[0] + "  " + ArticleText.plain(row[1])).multilineTextAlignment(.leading)
                                Spacer()
                                if target != nil { Image(systemName: "chevron.right").accessibilityHidden(true) }
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.disabled(target == nil)
                        Text(ArticleText.plain(row[2])).font(.subheadline).foregroundStyle(Color.tone(.muted))
                    }.padding(.bottom, 12)
                }
            } else { original }
        }
    }

    private var original: some View {
        Stack(isLazy: rows.count > 40) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                VStack(alignment: .leading, spacing: look.size * 0.6) {
                    ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                        if !cell.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                if column < header.count, !header[column].isEmpty {
                                    Text(verbatim: ArticleText.plain(header[column])).font(.meta).foregroundStyle(Color.tone(.muted))
                                }
                                Words(source: cell, path: path + [index, column], page: page, section: section, role: .cell(first: column == 0))
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, look.size * 0.8)
                .overlay(alignment: .top) { if index > 0 { Rectangle().fill(Color.tone(.rule)).frame(height: 1) } }
            }
        }
        .padding(.horizontal, 16)
        .background(Color.tone(.side), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct PictureView: View {
    let alt: String
    let source: String
    let page: ReaderPage
    @State private var picture: UIImage?
    @State private var damaged = false
    @Environment(Marking.self) private var marking

    var body: some View {
        Group {
            if let address = ArticleBlock.webAddress(source) {
                // Loading it here would tell another site what is being read.
                VStack(alignment: .leading, spacing: 0) {
                    Text(simplified: "图片没有存下" + (alt.isEmpty ? "" : "：\(alt)")).foregroundStyle(Color.tone(.muted)).padding(.top, 10)
                    HStack(spacing: 20) {
                        if let clipper = page.clipper {
                            let isFetching = clipper.fetching.contains(page.item.id)
                            Button(isFetching ? "正在下载…" : "下载图片") { Task { await clipper.fetchPictures(page.item.id) } }.disabled(isFetching).frame(minHeight: 44)
                        }
                        Link("在浏览器打开", destination: address).frame(minHeight: 44)
                    }
                }
                .buttonStyle(RoomyButton())
                .font(.callout).padding(.horizontal, 14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else if let picture {
                Button { if let name = ArticleBlock.attachment(source) { marking.file = .init(name: name) } } label: {
                    Image(uiImage: picture).resizable().scaledToFit()
                        .frame(maxWidth: picture.size.width)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(alt.isEmpty ? "图片" : alt).accessibilityHint("放大查看")
            } else if page.pictures == .failed {
                Note(text: "图片没有取到。", action: ("重试", { Task { await page.loadPictures() } }))
            } else if damaged || page.pictures == .ready && data == nil {
                Note(text: "这张图片缺失或已损坏\(alt.isEmpty ? "。" : "：\(alt)")")
            } else {
                // Also while decoding: a view without content would never start its task.
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.tone(.side)).frame(height: 160).overlay { ProgressView() }
                    .accessibilityLabel("正在读取图片")
            }
        }
        // Holding a picture takes it out, such as an advertisement that was collected with the article.
        .contextMenu {
            if page.canRemovePictures {
                Button("删除这张图片", systemImage: "trash", role: .destructive) { Task { await page.removePicture(source) } }
            }
        }
        .task(id: page.pictures) {
            guard page.pictures == .ready, picture == nil, let data else { return }
            let decoded = await Task.detached { decodePicture(data, pixels: 2400) }.value
            picture = decoded.map { UIImage(cgImage: $0) }
            damaged = decoded == nil
        }
    }

    private var data: Data? { ArticleBlock.attachment(source).flatMap { page.files[$0] } }
}

/// A small file can claim to be huge, so decode no more than a screen needs.
nonisolated func decodePicture(_ data: Data, pixels: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: pixels]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}
