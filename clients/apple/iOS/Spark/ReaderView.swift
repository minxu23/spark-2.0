import SparkCore
import SparkMobile
import SwiftUI

struct ReaderView: View {
    let page: ReaderPage
    @State private var top: Int?
    @Environment(\.scenePhase) private var phase
    @ScaledMetric(relativeTo: .title) private var size = 27.0

    var body: some View {
        Group {
            if page.document != nil {
                article
            } else if let problem = page.problem {
                ScrollView {
                    Note(text: problem, action: ("重试", { Task { await page.open() } })).padding(21)
                }
            } else {
                ProgressView("正在读取…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(.paper))
        .navigationBarTitleDisplayMode(.inline)
        .task { await page.open() }
        .onChange(of: phase) {
            if phase == .active { Task { await page.open() } }
        }
        .toolbar {
            if page.sections.count > 1 {
                ToolbarItem(placement: .principal) {
                    Picker("稿件", selection: Binding(get: { page.section }, set: page.show)) {
                        ForEach(page.sections, id: \.self) { Text($0.title(page.item.kind)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
        }
    }

    private var article: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                heading.id(-1)
                if page.current.isEmpty {
                    Note(text: "这份资料没有可读的文字。")
                }
                ForEach(page.current) { block in
                    BlockView(block: block, page: page)
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: 666)
            .padding(.horizontal, 21).padding(.bottom, 60)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: $top, anchor: .top)
        // Each draft is its own scroll view, so changing to the other one keeps both places.
        .id(page.section)
        .onAppear { top = page.placeID }
        // A newer text arrived while the older one was open, and a quote points into it.
        .onChange(of: page.document?.rev) { if let place = page.placeID { top = place } }
        .onChange(of: top) { page.placeID = top }
        .task(id: page.document?.rev) { await page.loadPictures() }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: page.document?.title ?? page.item.title)
                .font(.system(size: size, weight: .semibold)).lineSpacing(size * 0.2)
                .accessibilityAddTraits(.isHeader)
                .textSelection(.enabled)
            Text([page.item.category.flatMap { $0.isEmpty ? nil : $0 } ?? (page.item.kind == .job ? "节目" : "文章"), page.item.source ?? "",
                  Date(timeIntervalSince1970: Double(page.document?.updated ?? page.item.updated)).formatted(date: .long, time: .omitted)]
                .filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.meta).foregroundStyle(Color(.muted))
            if page.lostQuote { Note(text: "原文已经改动，没有找到引用的那一段。") }
            if let problem = page.problem { Note(text: problem, action: ("重试", { Task { await page.open() } })) }
        }
        .foregroundStyle(Color(.ink))
        .padding(.top, 16).padding(.bottom, 24)
    }
}

private extension ReadingSection {
    func title(_ kind: ResourceKind) -> String {
        switch self {
        case .summary: "小结"
        case .body: kind == .job ? "整理稿" : "正文"
        }
    }
}
