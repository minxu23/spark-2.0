import PDFKit
import SparkMobile
import SwiftUI

/// The files that came with an article. They stay in memory.
struct FilesView: View {
    let page: ReaderPage
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPhone) private var isPhone
    @State private var shown: Marking.File?

    var body: some View {
        NavigationStack {
            List {
                switch page.pictures {
                case .none, .loading: HStack { Spacer(); ProgressView("正在读取附件…"); Spacer() }.plainRow()
                case .failed: Note(text: "附件没有取到。", action: ("重试", { Task { await page.loadFiles() } })).plainRow()
                case .ready where page.files.isEmpty: Note(text: "这篇没有附件。").plainRow()
                case .ready:
                    ForEach(page.files.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { name in
                        let line = LabeledContent {
                            Text(Int64(page.files[name]?.count ?? 0), format: .byteCount(style: .file)).font(.meta)
                        } label: {
                            Text(verbatim: name)
                        }
                        .frame(minHeight: 44)
                        // This list is a small window in the middle of a large screen, too small for a page of a paper.
                        if isPhone {
                            NavigationLink { FileContent(page: page, name: name) } label: { line }.plainRow()
                        } else {
                            Button { shown = .init(name: name) } label: { line.contentShape(Rectangle()) }.buttonStyle(.plain).plainRow()
                        }
                    }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).background(Color.tone(.paper))
            .smallTitle("附件")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .task(id: page.document?.rev) { await page.loadFiles() }
        .fullScreenCover(item: $shown) { FileCover(page: page, name: $0.name) }
    }
}

/// One file over the article, opened from its place in the text.
struct FileCover: View {
    let page: ReaderPage
    let name: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            FileContent(page: page, name: name)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .task(id: page.document?.rev) { await page.loadFiles() }
    }
}

private struct FileContent: View {
    let page: ReaderPage
    let name: String

    var body: some View {
        Group {
            if let data = page.files[name] {
                if name.lowercased().hasSuffix(".pdf") {
                    if let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 {
                        PDFPages(document: document, start: page.page(of: name)) { page.setPage($0, of: name) }.ignoresSafeArea(edges: .bottom)
                    } else {
                        message("这个 PDF 打不开，可能已损坏或设了密码。")
                    }
                } else if let picture = decodePicture(data, pixels: 4096) {
                    ZoomedPicture(picture: UIImage(cgImage: picture)).ignoresSafeArea(edges: .bottom)
                } else {
                    message("手机上还不能预览这种文件。")
                }
            } else if page.pictures == .failed {
                Note(text: "附件没有取到。", action: ("重试", { Task { await page.loadFiles() } })).padding(21)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else if page.pictures == .ready || page.document == nil {
                message("这个附件缺失或已损坏。")
            } else {
                ProgressView("正在读取附件…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.tone(.side))
        .smallTitle(name)
    }

    private func message(_ text: String) -> some View {
        Note(text: text).padding(21).frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct PDFPages: UIViewRepresentable {
    let document: PDFDocument
    let start: Int
    let moved: (Int) -> Void

    final class Coordinator {
        var watch: Task<Void, Never>?
        deinit { watch?.cancel() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.backgroundColor = .clear
        view.document = document
        let first = document.page(at: min(max(0, start), document.pageCount - 1))
        context.coordinator.watch = Task { [weak view] in
            // Its size is known only after the first layout.
            await Task.yield()
            if let view, let first { view.go(to: first) }
            for await _ in NotificationCenter.default.notifications(named: .PDFViewPageChanged, object: view).map({ _ in () }) {
                guard let view, let page = view.currentPage, let document = view.document else { continue }
                moved(document.index(for: page))
            }
        }
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}

    static func dismantleUIView(_ view: PDFView, coordinator: Coordinator) { coordinator.watch?.cancel() }
}

private struct ZoomedPicture: UIViewRepresentable {
    let picture: UIImage

    final class Frame: UIScrollView, UIScrollViewDelegate {
        let image = UIImageView()
        private var fitted = CGSize.zero

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { image }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

        override func layoutSubviews() {
            super.layoutSubviews()
            // Only a new size fits the picture again. Zooming also comes through here.
            if bounds.size != fitted, let size = image.image?.size, size.width > 0, size.height > 0, bounds.width > 0 {
                fitted = bounds.size
                zoomScale = 1
                let scale = min(bounds.width / size.width, bounds.height / size.height)
                image.frame = CGRect(origin: .zero, size: CGSize(width: size.width * scale, height: size.height * scale))
                contentSize = image.frame.size
            }
            center()
        }

        private func center() {
            image.center = CGPoint(x: max(contentSize.width, bounds.width) / 2, y: max(contentSize.height, bounds.height) / 2)
        }
    }

    func makeUIView(context: Context) -> Frame {
        let view = Frame()
        view.image.image = picture
        view.addSubview(view.image)
        view.delegate = view
        view.maximumZoomScale = 6
        view.showsHorizontalScrollIndicator = false
        view.showsVerticalScrollIndicator = false
        return view
    }

    func updateUIView(_ view: Frame, context: Context) {}
}
