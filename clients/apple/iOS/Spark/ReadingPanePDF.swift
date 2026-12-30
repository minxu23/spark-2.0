import PDFKit
import SparkMobile
import SwiftUI

/// PDFKit owns the original file and its on-page selection. The text's scroll position is independent.
struct ReadingPDF: View {
    let page: ReaderPage
    let name: String
    let data: Data
    let text: () -> Void
    @Environment(SparkChrome.self) private var chrome
    @Environment(Place.self) private var place
    @Environment(\.sparkForm) private var form
    @Environment(\.sparkMargin) private var margin
    @ReadingLanguage private var label
    @State private var document: PDFDocument?
    @State private var invalid = false
    @State private var contents = [PDFChapter]()
    @State private var shelf = false
    @State private var index = 0
    @State private var frame = CGRect.zero
    @State private var navigator = PDFNavigator()

    private var layout: ReadingPaneLayout { ReadingPaneLayout(form: form, frame: frame, fold: place.fold) }
    private var inline: Bool { layout.inline && chrome.readerPanelOpen }
    private var drawer: Bool { !layout.inline && frame.width > 0 && chrome.readerPanelOpen }
    private var selected: PDFChapter? { contents.last { $0.index <= index } }

    var body: some View {
        Group {
            if let document {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        controls(document)
                        PDFPages(document: document, start: index, navigator: navigator) { new in
                            // Ignore late PDFKit callbacks after replacement or loss of access.
                            guard new != index, !page.isOver, page.document != nil, page.files[name] == data else { return }
                            index = new
                            page.setPage(new, of: name)
                        }
                        .frame(maxWidth: 660)
                        .padding(.horizontal, margin)
                        .padding(.top, 20)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(minWidth: layout.hinge?.start, maxWidth: layout.hinge?.start ?? .infinity)
                    if inline {
                        Color.tone(.rule).frame(width: 1)
                        if let hinge = layout.hinge { Color.clear.frame(width: max(0, hinge.end - hinge.start - 1)) }
                        sidebar(document).frame(width: layout.hinge == nil ? layout.rail : nil)
                    } else if layout.hinge != nil { Spacer(minLength: 0) }
                }
                .modifier(ReadingDrawer(open: drawer, close: { chrome.readerPanelOpen = false }) { sidebar(document) })
            } else if invalid {
                Note(text: label("这个 PDF 打不开，可能已损坏或设了密码。", "This PDF is damaged or password protected.")).padding(margin)
            } else {
                ProgressView(label("正在打开 PDF…", "Opening PDF…"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .background(Color.tone(.side))
        .task {
            guard document == nil, !page.isOver, page.document != nil, page.files[name] == data else { return }
            guard let file = PDFDocument(data: data), !file.isLocked, file.pageCount > 0 else {
                invalid = true
                return
            }
            index = min(max(page.page(of: name), 0), file.pageCount - 1)
            contents = PDFChapter.read(file)
            document = file
        }
    }

    private func controls(_ document: PDFDocument) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                directory.frame(maxWidth: .infinity, alignment: .leading)
                paging(document).fixedSize()
                returnButton.frame(maxWidth: .infinity, alignment: .trailing)
            }
            VStack(spacing: 0) {
                HStack { directory; Spacer(); returnButton }
                paging(document)
            }
        }
        .padding(.horizontal, margin).frame(minHeight: 48)
        .foregroundStyle(Color.tone(.accent)).background(Color.tone(.paper))
        .overlay(alignment: .bottom) { Color.tone(.rule).frame(height: 1) }
    }

    private var directory: some View {
        Button {
            chrome.readerPanelOpen = shelf || !chrome.readerPanelOpen
            shelf = false
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "list.bullet")
                Text(inline ? selected?.title ?? label("目录", "Contents") : label("目录", "Contents")).lineLimit(1)
            }.font(.subheadline).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
        }.accessibilityLabel(label("PDF 目录", "PDF contents"))
    }

    private var returnButton: some View {
        Button(action: text) {
            Text(label("文字稿", "Text")).font(.subheadline.weight(.medium)).fixedSize().frame(minWidth: 44, minHeight: 44)
        }
    }

    private func paging(_ document: PDFDocument) -> some View {
        HStack(spacing: 5) {
            Button { navigator.go(index - 1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                .disabled(index == 0).accessibilityLabel(label("上一页", "Previous page"))
            Text("\(index + 1) / \(document.pageCount)").monospacedDigit().foregroundStyle(Color.tone(.muted))
            Button { navigator.go(index + 1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                .disabled(index + 1 == document.pageCount).accessibilityLabel(label("下一页", "Next page"))
        }.font(.subheadline)
    }

    private func sidebar(_ document: PDFDocument) -> some View {
        let selectedID = selected?.id
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                ReadingTab(title: label("目录", "Contents"), selected: !shelf) { shelf = false }
                Spacer()
                ReadingTab(title: label("书架", "Library"), selected: shelf) { shelf = true }
            }
            .padding(.horizontal, 22)
            Color.tone(.rule).frame(height: 1)
            if shelf {
                ReadingShelf(page: page, leave: text)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: page.document?.title ?? page.item.title).font(.headline).foregroundStyle(Color.tone(.ink))
                    Text(label("\(document.pageCount) 页", "\(document.pageCount) pages")).font(.footnote).foregroundStyle(Color.tone(.muted))
                    Color.tone(.rule).frame(height: 1)
                }.padding(.horizontal, 22).padding(.top, 18)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            if contents.isEmpty {
                                ForEach(0..<document.pageCount, id: \.self) { number in
                                    row(number, title: label("第 \(number + 1) 页", "Page \(number + 1)"), selected: number == index)
                                        .id(number)
                                }
                            } else {
                                ForEach(contents) { item in
                                    row(item.index, title: item.title, selected: item.id == selectedID)
                                        .padding(.leading, CGFloat(min(item.depth, 3)) * 10).id(item.id)
                                }
                            }
                        }.padding(.horizontal, 22).padding(.vertical, 8)
                    }
                    .onChange(of: contents.isEmpty ? index : selectedID, initial: true) {
                        if let id = $1 { proxy.scrollTo(id, anchor: .center) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.tone(.paper))
    }

    private func row(_ number: Int, title: String, selected: Bool) -> some View {
        Button {
            navigator.go(number)
            if !layout.inline { chrome.readerPanelOpen = false }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if !contents.isEmpty { Text("\(number + 1)").monospacedDigit().font(.footnote) }
                Text(verbatim: title).multilineTextAlignment(.leading)
            }
            .font(.subheadline.weight(selected ? .semibold : .regular))
            .foregroundStyle(Color.tone(selected ? .accent : .ink))
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct PDFChapter: Identifiable {
    let id: Int
    let index: Int
    let title: String
    let depth: Int

    /// Do not follow web links or actions targeting another document.
    @MainActor static func read(_ file: PDFDocument) -> [Self] {
        guard let root = file.outlineRoot else { return [] }
        var result = [Self](), remaining = 4096
        func visit(_ group: PDFOutline, depth: Int) {
            guard depth < 12 else { return }
            for i in 0..<group.numberOfChildren {
                guard remaining > 0 else { return }
                remaining -= 1
                guard let child = group.child(at: i) else { continue }
                let target = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                if let page = target?.page, page.document === file, let title = child.label, !title.isEmpty {
                    let index = file.index(for: page)
                    if (0..<file.pageCount).contains(index) {
                        result.append(Self(id: result.count, index: index, title: title, depth: depth))
                    }
                }
                visit(child, depth: depth + 1)
            }
        }
        visit(root, depth: 0)
        return result
    }
}

@MainActor private final class PDFNavigator: NSObject {
    weak var view: PDFView?
    var moved: ((Int) -> Void)?

    func go(_ index: Int) {
        guard let view, let document = view.document, (0..<document.pageCount).contains(index),
              let target = document.page(at: index) else { return }
        view.go(to: target)
    }

    @objc func changed(_ event: Notification) {
        guard let view, let file = view.document, let current = view.currentPage else { return }
        let index = file.index(for: current)
        if (0..<file.pageCount).contains(index) { moved?(index) }
    }
}

private struct PDFPages: UIViewRepresentable {
    let document: PDFDocument
    let start: Int
    let navigator: PDFNavigator
    let moved: (Int) -> Void

    func makeCoordinator() -> PDFNavigator { navigator }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        view.backgroundColor = .clear
        view.document = document
        navigator.view = view
        navigator.moved = moved
        Task { @MainActor [weak view] in
            await Task.yield()
            guard let view, navigator.view === view else { return }
            navigator.go(start)
            NotificationCenter.default.addObserver(navigator, selector: #selector(PDFNavigator.changed(_:)),
                                                   name: .PDFViewPageChanged, object: view)
        }
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}

    static func dismantleUIView(_ view: PDFView, coordinator: PDFNavigator) {
        NotificationCenter.default.removeObserver(coordinator, name: .PDFViewPageChanged, object: view)
        if coordinator.view === view { coordinator.view = nil; coordinator.moved = nil }
    }
}
