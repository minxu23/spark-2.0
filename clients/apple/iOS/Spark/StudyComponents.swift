import SparkCore
import SparkMobile
import SwiftUI

/// UI labels follow the scene locale. Questions, excerpts and the archive format stay verbatim.
struct StudyWords {
    let english: Bool
    func callAsFunction(_ chinese: String, _ translation: String) -> String { english ? translation : chinese }

    func step(_ value: ResearchDialogue.Step) -> String {
        switch value {
        case .outline: self(value.rawValue, "Research plan")
        case .clarify: self(value.rawValue, "Clarify")
        case .debate: self(value.rawValue, "Challenge")
        case .writing: self(value.rawValue, "Write report")
        }
    }

    func status(_ value: ResearchVersions.Status?) -> String {
        switch value {
        case .draft: self("研究草稿", "Draft")
        case .partial: self("阶段报告", "Interim report")
        case .published: self("正式报告", "Published report")
        case nil: self("本机档案", "Local archive")
        }
    }
}

@propertyWrapper
struct StudyLanguage: DynamicProperty {
    @Environment(\.locale) private var locale
    var wrappedValue: StudyWords { StudyWords(english: locale.language.languageCode == .english) }
}

struct StudyTitle: View {
    let text: String
    @Environment(\.isPhone) private var isPhone
    @ScaledMetric(relativeTo: .title2) private var compact: CGFloat = 23
    @ScaledMetric(relativeTo: .title) private var large: CGFloat = 30

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: !isPhone ? large : compact, weight: .semibold))
            .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

struct StudyLabel: View {
    let text: String
    var tone: Tone = .accent

    var body: some View {
        Text(verbatim: text).font(.meta.weight(.semibold)).foregroundStyle(Color.tone(tone))
    }
}

struct StudyHeading: View {
    let text: String
    var body: some View {
        Text(verbatim: text).font(.body.weight(.semibold)).accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
    }
}

struct StudyLine: View {
    let label: String
    var tone: Tone = .accent
    let title: String
    var detail = ""
    var compact = false
    var icon = "chevron.right"
    @ScaledMetric(relativeTo: .callout) private var rowSize: CGFloat = 16.5
    @ScaledMetric(relativeTo: .footnote) private var detailSize: CGFloat = 13.5
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 7 : 12) {
                VStack(alignment: .leading, spacing: 4) {
                    if !label.isEmpty { StudyLabel(text: label, tone: tone).frame(minHeight: 21) }
                    Text(verbatim: title).font(compact ? .subheadline.weight(.medium) : .system(size: rowSize, weight: .medium))
                        .foregroundStyle(Color.tone(.ink)).lineSpacing(4).lineLimit(3).frame(minHeight: 24)
                    if !detail.isEmpty {
                        Text(verbatim: detail).font(.system(size: detailSize)).foregroundStyle(Color.tone(.muted)).lineSpacing(4).lineLimit(3).frame(minHeight: 22)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                Image(systemName: icon).font(.caption).foregroundStyle(Color.tone(.muted)).accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading).padding(.vertical, compact ? 13 : 14).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { StudyRule() }
    }
}

struct StudyRule: View {
    var body: some View { Color.tone(.rule).frame(height: 1).accessibilityHidden(true) }
}

struct StudyAction: ButtonStyle {
    var selected = true
    var primary = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, primary ? 18 : 14).padding(.vertical, primary ? 7 : 6)
            .frame(minWidth: 44, minHeight: 44)
            .foregroundStyle(Color.tone(primary ? .paper : selected ? .accent : .muted))
            .background(primary ? Color.tone(.accent) : selected ? Color.tone(.accent).opacity(0.12) : Color.tone(.soft),
                        in: RoundedRectangle(cornerRadius: 13))
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.45)
    }
}

struct StudyActions<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.isPhone) private var isPhone
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: !isPhone ? 23 : 16) { content }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 4) { content }
        }
        .font(.subheadline.weight(.medium))
    }
}

struct StudyField: View {
    let title: String
    @Binding var value: String
    var lines = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(verbatim: title).font(.subheadline).foregroundStyle(Color.tone(.muted))
            TextField(title, text: $value, axis: .vertical)
                .font(.callout).lineLimit(lines...8).lineSpacing(5).frame(minHeight: CGFloat(lines) * 25.6, alignment: .topLeading).padding(12)
                .overlay { RoundedRectangle(cornerRadius: 11).stroke(Color.tone(.rule)) }
        }
    }
}

extension ResearchArchive {
    var studyTitle: String { question.split(separator: "\n").first.map(String.init) ?? question }
    var studyPending: [Claim] {
        let affected = affectedClaims
        return claims.filter { $0.needsReview || affected.contains($0.id) }
    }
    var studyLead: String {
        if let claim = studyPending.first ?? claims.first { return readingLine(claim.text).prose }
        return readingLine(ResearchDialogue.Page.summary.text(in: markdown)).prose
    }
}

/// The panel and the pushed view share one window's selection. Changing sections
/// must not replace the navigation destination or lose unsaved text.
@MainActor @Observable final class StudyDesk: Hashable {
    enum Section: CaseIterable { case overview, research, materials, report }
    enum Detail: Hashable { case decisions, history }
    nonisolated static func == (lhs: StudyDesk, rhs: StudyDesk) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    var child: StudyDesk?
    var initialized = false
    var section: Section
    var detail: Detail?
    var frame = ResearchDialogue()
    var studyID: UUID?
    var showingChanges = false
    var archiveID: UUID?
    var archive: ResearchArchive?
    var reportPage: ResearchDialogue.Page = .summary
    var selectedCount = 0
    var busy = false
    var source: ReaderPage?
    var detailSource: ReaderPage?
    var invalidSample: String?
    var readingSource: Bool { source != nil || detailSource != nil || child?.readingSource == true }
    var pendingDetail: Detail?

    init(draft: ResearchDialogue = ResearchDialogue(), archive: UUID? = nil,
         section: Section = .research, detail: Detail? = nil) {
        self.section = section
        frame = draft
        archiveID = archive
        self.pendingDetail = detail
    }

    func show(_ section: Section) {
        detail = nil
        self.section = section
    }
}

/// Only readable local records can contribute even a title to the home page.
@MainActor @Observable final class StudyCatalog {
    private(set) var drafts = [Episodes.StudyFrame]()
    private(set) var reports = [ResearchArchive]()
    private(set) var failed = false
    private(set) var loading = false
    @ObservationIgnored private var request = 0
    private(set) var featured: ResearchArchive?

    func clear() {
        request += 1
        drafts = []
        reports = []
        featured = nil
        failed = false
        loading = false
    }

    func load(_ episodes: Episodes) async {
        request += 1
        let token = request
        loading = true
        defer { if token == request { loading = false } }
        do {
            let result = try await episodes.researchHistory()
            guard token == request, !Task.isCancelled else { return }
            reports = result
            featured = result.first { !$0.studyPending.isEmpty } ?? result.first
            do {
                drafts = try episodes.studyFrames()
                failed = false
            } catch {
                drafts = []
                failed = true
            }
        } catch {
            guard token == request, !Task.isCancelled else { return }
            reports = []
            featured = nil
            drafts = (try? episodes.studyFrames()) ?? []
            failed = true
        }
    }
}
/// Only verbatim article text follows the reading face. Interface labels and personal notes stay in the system face.
private struct PassageFace: ViewModifier {
    @ScaledMetric private var size: CGFloat
    init(size: CGFloat) { _size = ScaledMetric(wrappedValue: size, relativeTo: .body) }

    func body(content: Content) -> some View {
        let shelf = FontShelf.shared
        let _ = shelf.version
        content.font(Font(shelf.font(appearance.style.body, size: size, weight: .regular)))
    }
}

extension View {
    func passageFace(_ size: CGFloat = 17) -> some View { modifier(PassageFace(size: size)) }
}
