import CoreGraphics
import Foundation

/// Where a page leaves room between two letters, read from its drawing commands and the widths
/// that its fonts declare. PDFKit reports a substitute font and hides these places in the
/// boxes of the letters.
enum PDFGaps {
    struct Gap: Equatable {
        /// The edges of the two glyphs and their baseline, in the coordinates of the page,
        /// and the middle of each glyph.
        let left, right, y, size, before, after: CGFloat
    }

    struct Glyph: Equatable { let x0, x1, y, size: CGFloat }

    private static let mostGlyphs = 60_000
    /// A space that sets words apart, as a fraction of the size. Kerning stays below it, and so
    /// does the room between small capitals.
    private static let word: CGFloat = 0.14
    /// So much wider than the usual gap of its line, where a line is set apart letter by letter.
    private static let apart: CGFloat = 0.1

    static func glyphs(on page: CGPDFPage) -> [Glyph] {
        guard let dictionary = page.dictionary, let table = CGPDFOperatorTableCreate() else { return [] }
        defer { CGPDFOperatorTableRelease(table) }
        let scan = Scan(table: table)
        scan.register()
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        scan.run(stream, resources: resources(of: dictionary))
        return scan.glyphs
    }

    /// The places between the glyphs of one line that set words apart.
    static func gaps(in line: [Glyph]) -> [Gap] {
        var found = [(gap: Gap, width: CGFloat)](), reach: Glyph?
        for glyph in line.sorted(by: { $0.x0 < $1.x0 }) {
            if let last = reach {
                let size = max(last.size, glyph.size)
                found.append((Gap(left: last.x1, right: glyph.x0, y: glyph.y, size: size,
                                  before: (last.x0 + last.x1) / 2, after: (glyph.x0 + glyph.x1) / 2), (glyph.x0 - last.x1) / size))
            }
            if glyph.x1 >= reach?.x1 ?? -.infinity { reach = glyph }
        }
        guard !found.isEmpty else { return [] }
        let usual = found.map(\.width).sorted()[found.count / 2]
        let least = max(word, usual + apart)
        return found.filter { $0.width >= least }.map(\.gap)
    }

    /// A page may take its fonts from the pages above it.
    private static func resources(of page: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var node = page
        for _ in 0..<32 {
            if let found = dictionary(node, "Resources") { return found }
            guard let parent = dictionary(node, "Parent") else { return nil }
            node = parent
        }
        return nil
    }

    private static func dictionary(_ parent: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
        var found: CGPDFDictionaryRef?
        return CGPDFDictionaryGetDictionary(parent, key, &found) ? found : nil
    }
    private static func array(_ parent: CGPDFDictionaryRef, _ key: String) -> CGPDFArrayRef? {
        var found: CGPDFArrayRef?
        return CGPDFDictionaryGetArray(parent, key, &found) ? found : nil
    }
    private static func number(_ parent: CGPDFDictionaryRef, _ key: String) -> CGFloat? {
        var found: CGPDFReal = 0
        return CGPDFDictionaryGetNumber(parent, key, &found) ? found : nil
    }
    private static func number(_ array: CGPDFArrayRef, _ index: Int) -> CGFloat? {
        var found: CGPDFReal = 0
        return CGPDFArrayGetNumber(array, index, &found) ? found : nil
    }
    private static func name(_ parent: CGPDFDictionaryRef, _ key: String) -> String {
        var found: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(parent, key, &found), let found else { return "" }
        return String(cString: found)
    }

    private struct Font {
        var widths = [Int: CGFloat](), other: CGFloat = 0, bytes = 1

        /// Nil when the widths are not declared. The standard fonts may leave them out.
        init?(_ font: CGPDFDictionaryRef) {
            switch PDFGaps.name(font, "Subtype") {
            case "Type3":
                return nil
            case "Type0":
                var child: CGPDFDictionaryRef?
                guard PDFGaps.name(font, "Encoding") == "Identity-H", let children = PDFGaps.array(font, "DescendantFonts"),
                      CGPDFArrayGetDictionary(children, 0, &child), let child else { return nil }
                bytes = 2
                other = (PDFGaps.number(child, "DW") ?? 1000) / 1000
                guard let list = PDFGaps.array(child, "W") else { return }
                var i = 0
                while i + 1 < CGPDFArrayGetCount(list), widths.count < 70_000 {
                    guard let first = PDFGaps.number(list, i).flatMap({ Int(exactly: $0) }), (0...65_535).contains(first) else { return nil }
                    var each: CGPDFArrayRef?
                    if CGPDFArrayGetArray(list, i + 1, &each), let each {
                        for j in 0..<min(CGPDFArrayGetCount(each), 65_536) { widths[first + j] = (PDFGaps.number(each, j) ?? 0) / 1000 }
                        i += 2
                    } else {
                        guard let last = PDFGaps.number(list, i + 1).flatMap({ Int(exactly: $0) }), (first...65_535).contains(last),
                              let width = PDFGaps.number(list, i + 2) else { return nil }
                        for code in first...last { widths[code] = width / 1000 }
                        i += 3
                    }
                }
            default:
                guard let list = PDFGaps.array(font, "Widths"), let first = PDFGaps.number(font, "FirstChar").flatMap({ Int(exactly: $0) }),
                      (0...255).contains(first) else { return nil }
                for j in 0..<min(CGPDFArrayGetCount(list), 256) { widths[first + j] = (PDFGaps.number(list, j) ?? 0) / 1000 }
            }
        }
    }



    private struct State {
        var ctm = CGAffineTransform.identity
        var spacing: CGFloat = 0, wordSpacing: CGFloat = 0, stretch: CGFloat = 1, leading: CGFloat = 0, size: CGFloat = 0
        var font: Font?
    }

    private final class Scan {
        var glyphs = [Glyph]()
        private let table: CGPDFOperatorTableRef
        private var state = State(), stack = [State]()
        private var text = CGAffineTransform.identity, line = CGAffineTransform.identity
        /// After letters of unknown width, the place is unknown until the next line starts.
        private var isLost = false
        private var resources = [CGPDFDictionaryRef](), streams = [CGPDFContentStreamRef]()
        /// A page changes its font often, and the widths of a Chinese one are thousands. By the
        /// dictionary, because one name may mean another font in a form.
        private var fonts = [CGPDFDictionaryRef: Font?]()

        private func font(_ dictionary: CGPDFDictionaryRef) -> Font? {
            if let known = fonts[dictionary] { return known }
            let read = Font(dictionary)
            fonts.updateValue(read, forKey: dictionary)
            return read
        }

        init(table: CGPDFOperatorTableRef) { self.table = table }

        func run(_ stream: CGPDFContentStreamRef, resources found: CGPDFDictionaryRef?) {
            if let found { resources.append(found) }
            streams.append(stream)
            let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(self).toOpaque())
            CGPDFScannerScan(scanner)
            CGPDFScannerRelease(scanner)
            streams.removeLast()
            if found != nil { resources.removeLast() }
        }

        private func move(_ x: CGFloat, _ y: CGFloat) {
            line = CGAffineTransform(translationX: x, y: y).concatenating(line)
            text = line
            isLost = false
        }

        private func show(_ string: CGPDFStringRef) {
            guard let font = state.font, let bytes = CGPDFStringGetBytePtr(string) else { isLost = true; return }
            let count = CGPDFStringGetLength(string)
            var i = 0
            while i + font.bytes <= count, glyphs.count < PDFGaps.mostGlyphs {
                let code = font.bytes == 2 ? Int(bytes[i]) << 8 | Int(bytes[i + 1]) : Int(bytes[i])
                i += font.bytes
                let width = (font.widths[code] ?? font.other) * state.size
                let place = text.concatenating(state.ctm)
                let start = CGPoint.zero.applying(place), end = CGPoint(x: width * state.stretch, y: 0).applying(place)
                let size = state.size * hypot(place.c, place.d)
                // Only text that runs from left to right. Code 32 is a letter in the math fonts of TeX.
                if !isLost, abs(place.b) < 0.001, end.x > start.x, size > 0, size < 1000,
                   abs(start.x) < 1e6, abs(start.y) < 1e6 {
                    glyphs.append(Glyph(x0: start.x, x1: end.x, y: start.y, size: size))
                }
                let advance = (width + state.spacing + (font.bytes == 1 && code == 32 ? state.wordSpacing : 0)) * state.stretch
                text = CGAffineTransform(translationX: advance, y: 0).concatenating(text)
            }
        }

        func register() {
            func on(_ name: String, _ callback: @escaping CGPDFOperatorCallback) { CGPDFOperatorTableSetCallback(table, name, callback) }
            func scan(_ info: UnsafeMutableRawPointer?) -> Scan { Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue() }
            func pop(_ scanner: CGPDFScannerRef) -> CGFloat { var value: CGPDFReal = 0; CGPDFScannerPopNumber(scanner, &value); return value }
            func matrix(_ scanner: CGPDFScannerRef) -> CGAffineTransform {
                let f = pop(scanner), e = pop(scanner), d = pop(scanner), c = pop(scanner), b = pop(scanner), a = pop(scanner)
                return CGAffineTransform(a: a, b: b, c: c, d: d, tx: e, ty: f)
            }
            func string(_ scanner: CGPDFScannerRef) -> CGPDFStringRef? { var value: CGPDFStringRef?; CGPDFScannerPopString(scanner, &value); return value }

            on("q") { _, info in let s = scan(info); if s.stack.count < 256 { s.stack.append(s.state) } }
            on("Q") { _, info in let s = scan(info); if let state = s.stack.popLast() { s.state = state } }
            on("cm") { scanner, info in let s = scan(info); s.state.ctm = matrix(scanner).concatenating(s.state.ctm) }
            on("BT") { _, info in let s = scan(info); s.text = .identity; s.line = .identity; s.isLost = false }
            on("Tm") { scanner, info in let s = scan(info); s.line = matrix(scanner); s.text = s.line; s.isLost = false }
            on("Td") { scanner, info in let y = pop(scanner), x = pop(scanner); scan(info).move(x, y) }
            on("TD") { scanner, info in let s = scan(info); let y = pop(scanner), x = pop(scanner); s.state.leading = -y; s.move(x, y) }
            on("T*") { _, info in let s = scan(info); s.move(0, -s.state.leading) }
            on("TL") { scanner, info in scan(info).state.leading = pop(scanner) }
            on("Tc") { scanner, info in scan(info).state.spacing = pop(scanner) }
            on("Tw") { scanner, info in scan(info).state.wordSpacing = pop(scanner) }
            on("Tz") { scanner, info in scan(info).state.stretch = pop(scanner) / 100 }
            on("Tf") { scanner, info in
                let s = scan(info)
                s.state.size = pop(scanner)
                s.state.font = nil
                var key: UnsafePointer<CChar>?, font: CGPDFDictionaryRef?
                guard CGPDFScannerPopName(scanner, &key), let key, let resources = s.resources.last,
                      let fonts = PDFGaps.dictionary(resources, "Font"), CGPDFDictionaryGetDictionary(fonts, key, &font), let font else { return }
                s.state.font = s.font(font)
            }
            on("Tj") { scanner, info in if let value = string(scanner) { scan(info).show(value) } }
            on("'") { scanner, info in let s = scan(info); s.move(0, -s.state.leading); if let value = string(scanner) { s.show(value) } }
            on("\"") { scanner, info in
                let s = scan(info), value = string(scanner)
                s.state.spacing = pop(scanner); s.state.wordSpacing = pop(scanner)
                s.move(0, -s.state.leading)
                if let value { s.show(value) }
            }
            on("TJ") { scanner, info in
                let s = scan(info)
                var array: CGPDFArrayRef?
                guard CGPDFScannerPopArray(scanner, &array), let array else { return }
                for i in 0..<CGPDFArrayGetCount(array) {
                    var value: CGPDFStringRef?
                    if CGPDFArrayGetString(array, i, &value), let value {
                        s.show(value)
                    } else if let move = PDFGaps.number(array, i) {
                        s.text = CGAffineTransform(translationX: -move / 1000 * s.state.size * s.state.stretch, y: 0).concatenating(s.text)
                    }
                }
            }
            // A whole page may be drawn as one form.
            on("Do") { scanner, info in
                let s = scan(info)
                var key: UnsafePointer<CChar>?
                guard s.streams.count < 4, s.glyphs.count < PDFGaps.mostGlyphs, CGPDFScannerPopName(scanner, &key), let key,
                      let stream = s.streams.last, let object = CGPDFContentStreamGetResource(stream, "XObject", key) else { return }
                var form: CGPDFStreamRef?
                guard CGPDFObjectGetValue(object, .stream, &form), let form, let info = CGPDFStreamGetDictionary(form),
                      PDFGaps.name(info, "Subtype") == "Form" else { return }
                let saved = (s.state, s.stack, s.text, s.line)
                if let list = PDFGaps.array(info, "Matrix") {
                    let m = (0..<6).compactMap { PDFGaps.number(list, $0) }
                    if m.count == 6 { s.state.ctm = CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5]).concatenating(s.state.ctm) }
                }
                let own = PDFGaps.dictionary(info, "Resources") ?? s.resources.last
                if let own {
                    let content = CGPDFContentStreamCreateWithStream(form, own, stream)
                    s.run(content, resources: own)
                    CGPDFContentStreamRelease(content)
                }
                (s.state, s.stack, s.text, s.line) = saved
            }
        }
    }
}
