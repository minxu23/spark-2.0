import AppKit
import SparkCore
import SwiftUI

/// AppKit 的段落样式支持中文两端对齐和固定行高。
struct ReadingParagraph: NSViewRepresentable {
    let text: String
    let style: ReaderPreferences.Layout
    var prefix = ""
    var prefixColor = Theme.muted
    var highlight: String?
    var markdown = false
    @Environment(\.colorScheme) private var scheme

    private static let marks = try! NSRegularExpression(pattern: #"(?<!=)==([^= \t\n](?:(?:=?[^=\n])*=?[^= \t\n])?)==(?!=)"#)

    func makeNSView(context: Context) -> ParagraphLabel {
        let field = ParagraphLabel(wrappingLabelWithString: "")
        field.isSelectable = true
        field.maximumNumberOfLines = 0
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: ParagraphLabel, context: Context) {
        let font = NSFont(name: style.body, size: style.size) ?? .systemFont(ofSize: style.size)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = style.justified ? .justified : .left
        paragraph.minimumLineHeight = style.line * style.size
        paragraph.maximumLineHeight = paragraph.minimumLineHeight
        let color = NSColor(Theme.ink)
        let content = NSMutableAttributedString(string: prefix.isEmpty ? text : prefix + " " + text, attributes: [
            .font: font, .paragraphStyle: paragraph, .foregroundColor: color,
            .baselineOffset: max(0, (paragraph.minimumLineHeight - font.ascender + font.descender) / 2)
        ])
        if !prefix.isEmpty {
            let gap = NSRange(location: prefix.utf16.count, length: 1)
            content.addAttribute(.kern, value: style.size * 0.76 * 0.85 - (" " as NSString).size(withAttributes: [.font: font]).width, range: gap)
            content.addAttributes([.font: NSFont.systemFont(ofSize: style.size * 0.76, weight: .semibold),
                                   .foregroundColor: NSColor(prefixColor)], range: NSRange(location: 0, length: prefix.utf16.count))
        }
        // 只在显示层连接划线的前两个完整字符，原文与检索内容不变。
        var ranges = [NSRange]()
        if markdown {
            let matches = Self.marks.matches(in: AddressSigns.hidden(content.string), range: NSRange(location: 0, length: content.length))
            for match in matches.reversed() {
                let start = match.range.location
                content.deleteCharacters(in: NSRange(location: NSMaxRange(match.range) - 2, length: 2))
                content.deleteCharacters(in: NSRange(location: start, length: 2))
            }
            var removed = 0
            for match in matches {
                ranges.append(NSRange(location: match.range.location - removed, length: match.range.length - 4))
                removed += 4
            }
        } else if let highlight, !highlight.isEmpty, let range = content.string.range(of: highlight) {
            ranges.append(NSRange(range, in: content.string))
        }
        var inserted = 0
        for i in ranges.indices {
            ranges[i].location += inserted
            let part = (content.string as NSString).substring(with: ranges[i])
            let first = part.prefix(1).utf16.count
            if first < ranges[i].length {
                content.replaceCharacters(in: NSRange(location: ranges[i].location + first, length: 0), with: "\u{2060}")
                ranges[i].length += 1
                inserted += 1
            }
        }
        field.highlights = ranges
        field.night = scheme == .dark
        if !field.attributedStringValue.isEqual(to: content) { field.attributedStringValue = content }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ParagraphLabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0, let cell = nsView.cell else { return nil }
        let size = cell.cellSize(forBounds: .init(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }
}


// NSTextField 的背景色会铺满整行。按实际换行后的字形范围绘制，保留原生选词与复制。
final class ParagraphLabel: NSTextField {
    var highlights: [NSRange] = [] { didSet { if oldValue != highlights { needsDisplay = true } } }
    var night = false { didSet { if oldValue != night { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        if let highlight = highlights.first, let cell,
           let font = attributedStringValue.attribute(.font, at: highlight.location, effectiveRange: nil) as? NSFont {
            let frame = cell.drawingRect(forBounds: bounds)
            let layout = NSLayoutManager()
            let storage = NSTextStorage(attributedString: attributedStringValue)
            let container = NSTextContainer(size: NSSize(width: frame.width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 2
            storage.addLayoutManager(layout)
            layout.addTextContainer(container)
            layout.ensureLayout(for: container)
            for highlight in highlights {
                let glyphs = layout.glyphRange(forCharacterRange: highlight, actualCharacterRange: nil)
                NSColor(Theme.mark).setFill()
                layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                               in: container) { rect, _ in
                    let em = min(rect.height, font.ascender - font.descender)
                    let top = self.night ? 0 : em * 0.38
                    let y = frame.minY + rect.midY - em / 2 + top
                    NSRect(x: frame.minX + rect.minX, y: y, width: rect.width, height: em - top).fill()
                }
            }
        }
        super.draw(dirtyRect)
    }
}
