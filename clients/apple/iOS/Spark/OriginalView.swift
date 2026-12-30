import SparkCore
import SparkMobile
import SwiftUI
import WebKit

/// Use the same local paragraphs and attachment provider as the reader. Only "网页" visits the site.
struct OriginalView: View {
    struct Address: Identifiable {
        /// Always an encrypted one.
        let inside: URL
        /// As the article has it, for the browser.
        let original: URL
        var id: URL { original }

        /// Nil for what only the browser may open.
        init?(_ original: URL) {
            guard let inside = Clipper.inside(original) else { return nil }
            (self.inside, self.original) = (inside, original)
        }
    }

    let item: ShelfItem
    let address: Address
    var stored: ReaderPage? = nil
    /// Nil until the text was read.
    @State private var found: (title: String, page: ReaderPage)?
    @State private var problem: String?
    @State private var isWhole = false
    @State private var tries = 0
    @State private var marking = Marking()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.look) private var look
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityVoiceOverEnabled) private var spoken

    private var paper: Color { appearance.style.sheet.color ?? Color.tone(.paper) }

    var body: some View {
        NavigationStack {
            Group {
                if isWhole { SitePage(address: address.inside) } else if let found { text(found.title, found.page) } else if let problem {
                    ScrollView { Note(text: problem, action: ("重试", { tries += 1 })).padding(21) }
                } else { ProgressView("正在提取正文…").frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .background(paper.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(paper, for: .navigationBar).toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("返回", systemImage: "chevron.left") { dismiss() }.tint(Color.tone(.ink)) }
                ToolbarItem(placement: .principal) {
                    Picker("看什么", selection: $isWhole) { Text("正文").tag(false); Text("网页").tag(true) }.pickerStyle(.segmented).fixedSize()
                }
                ToolbarItem(placement: .topBarTrailing) { Link(destination: address.original) { Label("在浏览器中打开", systemImage: "safari").labelStyle(.iconOnly) } }
            }
        }
        // A cover takes the appearance of the window, and not that of the paper.
        .environment(\.look, look).environment(\.colorScheme, scheme).environment(marking)
        .sheet(item: $marking.footnote) { note in FootnoteView(label: note.label, text: found?.page.footnote(note.label, in: note.section)) }
        .task(id: tries) {
            guard found == nil else { return }
            let savedClip = item.category == "剪藏" || (item.category ?? "").isEmpty
            if let stored, savedClip, stored.item.id == item.id,
               stored.document != nil, stored.clipper?.states[item.id] == nil,
               !stored.shown(asSummary: false, in: .both).isEmpty {
                found = (item.title, stored)
                return
            }
            if savedClip {
                problem = "这篇还没有可用的本地正文。请返回阅读页补取，或切到「网页」查看。"
                return
            }
            problem = nil
            do { found = try await Clipper.glance(at: address.inside, of: item) } catch {
                guard !Task.isCancelled else { return }
                if (error as NSError).domain == NSURLErrorDomain, [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed].contains((error as NSError).code) {
                    problem = "没有网络，联网后再打开。"
                } else { (problem, isWhole) = ("没有提取到正文，可以看「网页」。", true) }
            }
        }
    }

    private func text(_ title: String, _ page: ReaderPage) -> some View {
        // VoiceOver reads one paragraph after the other.
        let shown = page.shown(asSummary: false, in: .both), rows = spoken ? shown.map(ReadingRow.block) : ReadingRow.rows(shown, start: nil)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 16) {
                    Text(verbatim: address.inside.host() ?? address.inside.absoluteString).font(.meta).foregroundStyle(Color.tone(.muted))
                    ArticleTitle(text: title.isEmpty ? item.title : title)
                }
                .padding(.vertical, 24)
                ForEach(rows) { row in
                    switch row {
                    case .block(let block): BlockView(block: block, page: page, section: .body)
                    case .run(let pieces): RunView(pieces: pieces, page: page, section: .body) { _ in }
                    }
                }
            }
            .frame(maxWidth: appearance.style.width)
            .padding(.horizontal, appearance.style.margin).padding(.bottom, 60)
            .frame(maxWidth: .infinity)
        }
    }
}

/// The page as its site made it, in its own colours.
private struct SitePage: View {
    let address: URL
    @State private var view: WKWebView?
    @State private var guide = Guide()

    var body: some View {
        // Not a group: an empty one never appears, and takes the bars of the page with it.
        ZStack {
            if guide.isBroken { ScrollView { Note(text: "这个网页在这里打不开。可以重试，或用右上角的按钮在浏览器中打开。", action: ("重试", load)).padding(21) } }
            else if let view { WebHolder(view: view).ignoresSafeArea(edges: .bottom) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { if view == nil { load() } }
        .onDisappear { view?.stopLoading() }
    }

    private func load() {
        guide.isBroken = false
        let new = WKWebView.passing(guide, to: address)
        new.allowsBackForwardNavigationGestures = true
        view = new
    }

    @Observable final class Guide: WebGuide {
        var isBroken = false

        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { fail(error) }
        func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { fail(error) }
        override func refused() { isBroken = true }
        func webViewWebContentProcessDidTerminate(_ view: WKWebView) { isBroken = true }

        private func fail(_ error: any Error) {
            // Another address took its place, or the guide above stopped it.
            let error = error as NSError
            if error.code != NSURLErrorCancelled, !(error.domain == "WebKitErrorDomain" && error.code == 102) { isBroken = true }
        }
    }
}
