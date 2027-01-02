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

    func status(_ version: ResearchVersions.Version?) -> String {
        if let tally = version?.tally {
            return self("部分签发 \(tally.signed)/\(tally.total)", "Partly signed \(tally.signed)/\(tally.total)")
        }
        return status(version?.status)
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
    @Environment(\.sparkForm) private var form
    @ScaledMetric(relativeTo: .title2) private var compact: CGFloat = 23
    @ScaledMetric(relativeTo: .title) private var large: CGFloat = 26

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: form == .pad ? large : compact, weight: .semibold))
            .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

struct StudyLabel: View {
    let text: String
    var tone: Tone = .accent

    var body: some View {
        Text(verbatim: text).font(.footnote.weight(.semibold)).foregroundStyle(Color.tone(tone))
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
    /// A label says what something is. Blue is for what can be tapped.
    var tone: Tone = .muted
    let title: String
    var detail = ""
    var passageDetail = false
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
                        Group {
                            if passageDetail { Text(verbatim: detail).passageFace() }
                            else { Text(verbatim: detail).font(.system(size: detailSize)) }
                        }.foregroundStyle(Color.tone(.muted)).lineSpacing(4).lineLimit(3).frame(minHeight: 22)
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
            .foregroundStyle(primary ? Color.sparkPair(0xFFFFFF, 0x111C30) : Color.tone(selected ? .accent : .muted))
            .background(primary ? Color.sparkPair(0x1758BB, 0x95BDFF) : selected ? Color.tone(.accent).opacity(0.12) : Color.tone(.soft),
                        in: RoundedRectangle(cornerRadius: 13))
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.45)
    }
}

struct StudyActions<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.sparkForm) private var form
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: form == .pad ? 23 : 16) { content }.fixedSize(horizontal: true, vertical: false)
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
    func pendingClaims(after records: [StudyDecision], now: Date = .now) -> [Claim] {
        var latest = [String: StudyDecision]()
        for record in records { latest[record.claim] = record }
        return studyPending.filter { claim in
            guard let decision = latest[claim.id] else { return true }
            return decision.action == .uncertain || (decision.due ?? .distantFuture) <= now
        }
    }

    func leadClaim(after records: [StudyDecision]) -> Claim? {
        pendingClaims(after: records).first ?? studyPending.first ?? claims.first
    }

    func studyText(_ claim: Claim) -> String {
        let value = readingLine(claim.text).prose
        let prefix = "【" + claim.kind.rawValue + "】"
        return value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : value
    }
    var studyLead: String {
        if let claim = studyPending.first ?? claims.first { return studyText(claim) }
        return readingLine(ResearchDialogue.Page.summary.text(in: markdown)).prose
    }
}

/// The panel and the pushed view share one window's selection. Changing sections
/// must not replace the navigation destination or lose unsaved text.
@MainActor @Observable final class StudyDesk: Hashable {
    enum Section: CaseIterable { case overview, research, materials, report }
    enum Detail: Hashable { case decisions, history, proofs, judgments }
    enum ReviewStep: Hashable {
        case review, revision, confirm, saved, history, previous(Int), restore(Int), keep, later
    }
    var reviewStep = ReviewStep.review
    var proposed = ""
    var reason = ""
    var decisions = [StudyDecision]()
    var reviewing: String?
    var citationDraft: (archive: UUID, claim: String, revision: UUID?, toggled: Set<Int>)?
    var acceptSelection = false
    var showingBasket = false
    var addingSource: String?
    var choosingSources = false
    var listing = false
    var lookupWords = ""
    var lookupResult: Episodes.ReadingSample?
    var picks = [Episodes.ReadingSample]()

    func revisions(for claim: String) -> [StudyDecision] {
        decisions.filter { $0.claim == claim && $0.action == .revise }
    }

    func openReview(_ step: ReviewStep = .review, claim: String? = nil) {
        reviewing = claim
        citationDraft = nil
        reviewStep = step
        proposed = ""
        reason = ""
        detail = .decisions
    }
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
    var parentReport: UUID?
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
        if detail == .judgments { reviewStep = .history }
        self.pendingDetail = detail
    }

    func show(_ section: Section) {
        detail = nil
        choosingSources = false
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

/// The phone shares the shell's tools. Duo and iPad already show them outside the page.
struct StudyBar<Actions: View>: View {
    let back: String
    let title: String
    let goBack: () -> Void
    @ViewBuilder let actions: Actions
    @Environment(\.sparkMargin) private var margin
    @Environment(\.sparkForm) private var form

    var body: some View {
        HStack(spacing: 6) {
            Button(action: goBack) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left")
                    Text(verbatim: back).lineLimit(1).minimumScaleFactor(0.75)
                }.frame(minWidth: 44, minHeight: 44)
            }.foregroundStyle(Color.tone(.accent))
            Spacer(minLength: 0)
            actions
            if form == .phone {
                SparkTools().padding(.trailing, -10)
            } else {
                Text(verbatim: title).font(.footnote).lineLimit(1).foregroundStyle(Color.tone(.muted))
            }
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, margin)
        .frame(minHeight: form == .phone ? 56 : form == .pad ? 48 : 58)
        .background(Color.tone(.paper))
    }
}
