import SparkMobile
import SwiftUI

/// The files that came with an article. They stay in memory.
struct FilesView: View {
    @ReadingLanguage private var label
    let page: ReaderPage
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPhone) private var isPhone
    @State private var shown: Marking.File?
    @State private var leaving = false

    var body: some View {
        NavigationStack {
            List {
                switch page.pictures {
                case .none, .loading: HStack { Spacer(); ProgressView(label("正在读取附件…", "Loading attachments…")); Spacer() }.plainRow()
                case .failed: Note(text: label("附件没有取到。", "Could not load attachments."), action: (label("重试", "Retry"), { Task { await page.loadFiles() } })).plainRow()
                case .ready where page.files.isEmpty: Note(text: label("这篇没有附件。", "No attachments.")).plainRow()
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
                            NavigationLink { FileContent(page: page, name: name, text: { dismiss() }) } label: { line }.plainRow()
                        } else {
                            Button { shown = .init(name: name) } label: { line.contentShape(Rectangle()) }.buttonStyle(.plain).plainRow()
                        }
                    }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).background(Color.tone(.paper))
            .smallTitle(label("附件", "Attachments"))
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(label("完成", "Done")) { dismiss() } } }
        }
        .task(id: page.document?.rev) { await page.loadFiles() }
        .fullScreenCover(item: $shown, onDismiss: { if leaving { dismiss() } }) {
            FileCover(page: page, name: $0.name, returnToText: { leaving = true })
        }
    }
}

/// One file over the article, opened from its place in the text.
struct FileCover: View {
    @ReadingLanguage private var label
    let page: ReaderPage
    let name: String
    var returnToText: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            FileContent(page: page, name: name, text: { dismiss(); returnToText?() })
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(label("完成", "Done")) { dismiss() } } }
        }
        .task(id: page.document?.rev) { await page.loadFiles() }
    }
}

/// Open a paper by its authorized attachments only. A web link in its text is never a local PDF.
struct ReadingPDFEntry: View {
    let page: ReaderPage
    @Environment(\.dismiss) private var dismiss
    @ReadingLanguage private var label
    @State private var chosen: String?

    var body: some View {
        let names = page.files.keys.filter { $0.lowercased().hasSuffix(".pdf") }.sorted()
        Group {
            if page.document == nil || page.isOver {
                Note(text: page.problem ?? label("资料不可用", "Document unavailable"))
            } else if let chosen, names.contains(chosen) {
                FileContent(page: page, name: chosen, text: { dismiss() })
                    .toolbar { ToolbarItem(placement: .topBarTrailing) {
                        Button(label("切换附件", "Choose PDF")) { self.chosen = nil }
                    } }
            } else if let paper = page.paper, names.contains(paper) {
                FileContent(page: page, name: paper, text: { dismiss() })
            } else if names.count == 1, let first = names.first {
                FileContent(page: page, name: first, text: { dismiss() })
            } else if page.pictures == .ready {
                if names.isEmpty {
                    Note(text: label("这篇论文没有可读取的 PDF 附件。", "This paper has no available PDF attachment."))
                } else {
                    List(names, id: \.self) { name in
                        Button(name) { chosen = name }.plainRow()
                    }
                    .listStyle(.plain).scrollContentBackground(.hidden)
                }
            } else if page.pictures == .failed {
                Note(text: label("附件没有取到。", "Could not load attachments."), action: (label("重试", "Retry"), { Task { await page.loadFiles() } }))
            } else {
                ProgressView(label("正在读取附件…", "Loading attachments…"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.tone(.paper))
        .navigationTitle(label("PDF 原页", "PDF")).navigationBarTitleDisplayMode(.inline)
        .onChange(of: page.document?.rev) { chosen = nil }
        .task(id: page.document?.rev) { await page.loadFiles() }
    }
}

private struct FileContent: View {
    let page: ReaderPage
    let name: String
    let text: () -> Void
    @Environment(\.sparkMargin) private var margin
    @ReadingLanguage private var label

    var body: some View {
        Group {
            if page.document == nil || page.isOver {
                message(page.problem ?? label("资料不可用", "Document unavailable"))
            } else if let data = page.files[name] {
                if name.lowercased().hasSuffix(".pdf") {
                    ReadingPDF(page: page, name: name, data: data, text: text)
                        .id(name).id(page.document?.rev)
                } else if let picture = decodePicture(data, pixels: 4096) {
                    ZoomedPicture(picture: UIImage(cgImage: picture)).ignoresSafeArea(edges: .bottom)
                } else {
                    message(label("当前设备还不能预览这种文件。", "This file cannot be previewed on this device."))
                }
            } else if page.pictures == .failed {
                Note(text: label("附件没有取到。", "Could not load attachments."), action: (label("重试", "Retry"), { Task { await page.loadFiles() } })).padding(margin)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else if page.pictures == .ready {
                message(label("这个附件缺失或已损坏。", "This attachment is missing or damaged."))
            } else {
                ProgressView(label("正在读取附件…", "Loading attachments…")).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.tone(.side))
        .smallTitle(name.lowercased().hasSuffix(".pdf") ? label("PDF 原页", "PDF") : name)
    }

    private func message(_ text: String) -> some View {
        Note(text: text).padding(margin).frame(maxHeight: .infinity, alignment: .top)
    }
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
