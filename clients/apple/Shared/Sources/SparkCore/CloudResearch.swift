import Foundation
import Observation

/// What a service says about research on its `capabilities`. Everything beyond the version is missing from an older one.
public struct CloudResearchCapability: Codable, Sendable, Equatable {
    public struct Model: Codable, Sendable, Equatable {
        public let provider, name: String
    }
    public let version: Int
    public let topic, tracking: Bool?
    /// Why no topic can be started.
    public let reason: String?
    /// The small model of the service that looks for what names miss. Empty without one.
    public let trackingModel: String?
    /// For one member in 24 hours, in millionths of a US dollar.
    public let daily: Int64?
    /// How many articles one task may name.
    public let materials: Int?
    public let model: Model?
}

/// Whether the entrance to research on a service is open, and if not, why. The cases are in `contracts/formats/research-task.json`.
public enum CloudResearchEntry: String, Codable, Sendable, CaseIterable {
    case old, role, account, off, model, price, other, ready

    public init(_ capability: CloudResearchCapability?) {
        guard let capability, capability.version >= 2 else { self = .old; return }
        let reason = capability.reason ?? ""
        if capability.topic == true, reason.isEmpty { self = .ready; return }
        self = [.role, .account, .off, .model, .price].first { $0.rawValue == reason } ?? .other
    }

    /// For the person, with what to do about it. Nil when nothing is in the way.
    public var words: String? {
        switch self {
        case .ready: nil
        case .old: "这个服务还没有更新，暂时不能在上面做研究。请联系管理员更新服务。"
        case .role: "你在这个服务里是访客，只能查看与你共享的资料，不能发起研究。"
        case .account: "这个账号现在不能使用，不能发起研究。"
        case .off: "管理员还没有打开云端研究。需要时请联系管理员。"
        case .model: "你还没有在这个服务上选好模型。请先在网页版或Mac的“模型”里填写自己的模型服务，再回来发起专题研究。"
        case .price: "查不到你所选模型的价格，没法守住费用上限，所以不能发起专题研究。请换一个模型，或请管理员填写单价。"
        case .other: "这个服务暂时不能发起研究。请更新Spark后再看，或联系管理员。"
        }
    }
}

/// A task as the service lists it.
public struct CloudResearchTask: Decodable, Sendable, Hashable, Identifiable {
    public private(set) var progress: ResearchProgress
    public let kind: ResearchTask.Kind
    public let question: String
    /// How many articles it was given.
    public let materials: Int
    public let limit: Int64
    public var id: UUID { progress.task }

    private enum CodingKeys: String, CodingKey { case kind, question, materials, limit }

    public init(from decoder: Decoder) throws {
        progress = try ResearchProgress(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decode(ResearchTask.Kind.self, forKey: .kind)
        question = try values.decode(String.self, forKey: .question)
        materials = try values.decode(Int.self, forKey: .materials)
        limit = try values.decode(Int64.self, forKey: .limit)
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    public var isOpen: Bool { [.waiting, .running, .paused].contains(progress.state) }

    /// What a step may cost at most is counted before it is sent, and the bill takes its place afterwards. A step that was broken off has no bill.
    public var spending: String { (progress.result == nil && progress.spent > 0 ? "已花和预留" : "已花") + CloudResearch.dollars(progress.spent) }

    mutating func take(_ report: ResearchProgress) { if report.follows(progress) { progress = report } }

    public var words: String {
        let (done, all) = (progress.done, progress.all)
        switch progress.state {
        case .waiting where kind == .tracking: return done == 0 ? "正在跟踪，每天查看一次" : "正在跟踪，已查看\(done)次"
        case .waiting: return done == 0 ? "等待开始" : "等待继续，已完成\(done)/\(all)"
        case .running: return all == 0 ? "正在研究" : "正在研究，已完成\(done)/\(all)"
        case .paused: return "已暂停"
        case .failed: return "没有完成，请重新发起"
        case .finished where progress.result != nil: return "报告已写好"
        // Somebody stopped it, or it came to its end without a word about the question.
        case .finished where kind == .topic && all > 0 && done >= all: return "所选资料里没有与问题有关的内容"
        case .finished: return "已停止"
        case .refused:
            return switch progress.refusal {
            case .material: "已停下：有资料改过、删除了，或不能用于研究"
            case .consent where kind == .tracking: "已停下：跟踪已到期，请重新发起"
            case .consent: "已停下：费用到了上限、模型换过，或同意已过期"
            case .localOnly: "已停下：有资料只能留在本机"
            case .stranger, nil: "已停下：账号不能再使用这个服务"
            }
        }
    }
}

/// What the service says before anything starts: which of the articles it can use, and what the research costs at most.
public struct CloudResearchOffer: Decodable, Sendable, Equatable {
    public struct Item: Decodable, Sendable, Equatable {
        public let material, revision: String
        public let usable: Bool
    }
    public let materials: [Item]
    /// In millionths of a US dollar. The same number is the limit that the person agrees to.
    public let most: Int64
    public let parts: Int
    /// Paragraphs that are too long for one request.
    public let skipped: Int
    /// What may still be spent in these 24 hours.
    public let left: Int64
    public let model: CloudResearchCapability.Model

    public var usable: [MaterialResult.Source] { materials.filter(\.usable).map { .init(material: $0.material, revision: $0.revision) } }
    public var canStart: Bool { most > 0 && !usable.isEmpty }
    /// The rest is done on the following day.
    public var takesLonger: Bool { most > left }
    /// Whether the person would agree to the same again. What is left of the day does not count.
    func asks(theSameAs other: CloudResearchOffer) -> Bool {
        (materials, most, skipped, model) == (other.materials, other.most, other.skipped, other.model)
    }
}

/// What tracking found on the shelf.
public struct CloudResearchFindings: Decodable, Sendable, Equatable {
    public struct Item: Decodable, Sendable, Equatable, Identifiable {
        public let sequence: Int
        public let material, reason, word: String
        /// Empty when the article is gone.
        public let title: String?
        public let at: Int64
        public let related: Bool?
        public var id: Int { sequence }

        /// What can be opened.
        public var target: (kind: ResourceKind, id: String)? {
            guard reason != "removed", !material.isEmpty else { return nil }
            return material.hasPrefix("job:") ? (.job, String(material.dropFirst(4))) : (.doc, material)
        }
        public var words: String {
            switch reason {
            case "added" where !word.isEmpty: related == false ? "提到“\(word)”，小模型认为关系不大" : "提到“\(word)”"
            case "added": "小模型认为有关"
            case "revised": "内容有更新"
            case "removed": "已移除或不再共享"
            default: "有变化"
            }
        }
    }
    public let items: [Item]
    public let next: Int
    public let hasMore: Bool
    /// Articles that the small model has yet to read, and those it could not.
    public let waiting, missed: Int
}

public struct CloudResearchFound: Sendable, Equatable {
    public let items: [CloudResearchFindings.Item]
    public let waiting, missed: Int

    /// What the list may lack.
    public func note(smallModel: Bool) -> String? {
        let parts = [smallModel ? nil : "只按名称查找，换了说法的资料可能会漏掉。", waiting > 0 ? "还有\(waiting)篇等小模型查看。" : nil,
                     missed > 0 ? "有\(missed)篇小模型没有查成，可能有遗漏。" : nil].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined()
    }
}

/// The identity and the capability, as they are now.
public struct CloudResearchState: Decodable, Sendable, Equatable {
    public let workspace, member, service: String
    public let research: CloudResearchCapability?
}

/// The questions to a service. A failure is told as a `ReadingProblem`.
public protocol CloudResearchService: Sendable {
    func researchState() async throws -> CloudResearchState
    func researchTasks() async throws -> [CloudResearchTask]
    func prepareResearch(_ materials: [String], question: String) async throws -> CloudResearchOffer
    /// The same task may be sent again after a lost answer. The service starts it once.
    /// `model` is the one that the person saw. The service refuses when another was chosen since.
    func startResearch(_ task: ResearchTask, model: CloudResearchCapability.Model?) async throws -> ResearchProgress
    func stopResearch(_ id: UUID) async throws -> ResearchProgress
    func researchFindings(_ id: UUID, after: Int) async throws -> CloudResearchFindings
    /// The person's own articles there.
    func researchShelf(query: String, after: String) async throws -> ShelfPage
}

/// Starting, watching and stopping research on one service, for the Mac and the phones alike.
@MainActor @Observable public final class CloudResearch {
    /// A phone is no place to put much material together. An iPad or a Mac takes as many as the service does.
    public static let phoneMaterials = 10
    static let consentDays: Int64 = 30, trackingDays: Int64 = 365

    public let service: any CloudResearchService
    /// Changes when a foldable is opened or a window gets another size.
    public var isPhone: Bool
    /// Nil until the service has answered.
    public private(set) var state: CloudResearchState?
    public private(set) var tasks: [CloudResearchTask]?
    public private(set) var loading = false
    /// Why the list is not there, or a stop did not work.
    public private(set) var problem: String?
    public private(set) var stopping = Set<UUID>()

    // What is being written. Any change of it makes an offer void.
    public var kind = ResearchTask.Kind.topic { didSet { if kind != oldValue { change() } } }
    public var question = "" { didSet { if question != oldValue { change() } } }
    public private(set) var picked = [ShelfItem]()
    public private(set) var offer: CloudResearchOffer?
    public private(set) var busy = false
    /// What is in the way of the start, or has changed since the person looked.
    public private(set) var note: String?
    /// The answer to a start was lost. Until the service answers again only the same task may be sent.
    public private(set) var uncertain: ResearchTask?
    @ObservationIgnored private var agreed: CloudResearchCapability.Model?
    @ObservationIgnored private var again = false

    @ObservationIgnored private var round = 0
    @ObservationIgnored private let now: @Sendable () -> Date

    public init(_ service: any CloudResearchService, isPhone: Bool, now: @escaping @Sendable () -> Date = { Date() }) {
        (self.service, self.isPhone, self.now) = (service, isPhone, now)
    }

    public var capability: CloudResearchCapability? { state?.research }
    public var entry: CloudResearchEntry? { state.map { CloudResearchEntry($0.research) } }
    public var canTrack: Bool { (capability?.version ?? 0) >= 2 && capability?.tracking == true }
    public var canBegin: Bool { entry == .ready || canTrack }
    public var hasSmallModel: Bool { capability?.trackingModel?.isEmpty == false }
    public var most: Int { min(capability?.materials ?? 50, isPhone ? Self.phoneMaterials : .max) }
    public var isWatching: Bool { tasks?.contains { $0.isOpen && $0.kind == .topic } == true }

    // MARK: The list

    public func load() async {
        // What was asked before a start or a stop may not know of it yet, so it is asked once more.
        guard !loading else { again = true; return }
        loading = true
        defer { loading = false }
        repeat {
            again = false
            await read()
        } while again && !Task.isCancelled
    }

    private func read() async {
        do {
            let state = try await service.researchState()
            self.state = state
            // Someone who chose a topic before may not start one any more.
            if CloudResearchEntry(state.research) != .ready, canTrack, uncertain == nil, !busy { kind = .tracking }
            if ![.old, .role, .account].contains(CloudResearchEntry(state.research)) { take(try await service.researchTasks()) }
            problem = nil
        } catch is CancellationError {
        } catch { problem = Self.words(error) }
    }

    private func take(_ listed: [CloudResearchTask]) {
        let known = Dictionary((tasks ?? []).map { ($0.id, $0.progress) }) { $1 }
        tasks = listed.map { row in
            var row = row
            if let earlier = known[row.id] { row.take(earlier) }
            return row
        }
    }

    public func stop(_ task: CloudResearchTask) async {
        guard stopping.insert(task.id).inserted else { return }
        defer { stopping.remove(task.id) }
        do {
            let report = try await service.stopResearch(task.id)
            if let index = tasks?.firstIndex(where: { $0.id == task.id }) { tasks?[index].take(report) }
            problem = nil
        } catch { problem = "没有确认停止。" + Self.words(error) }
    }

    /// All of it, the newest first. A service keeps 2000 for a task.
    public func findings(_ id: UUID) async throws -> CloudResearchFound {
        var items = [CloudResearchFindings.Item](), after = 0
        while true {
            let page = try await service.researchFindings(id, after: after)
            items += page.items
            guard page.hasMore, page.next > after else { return CloudResearchFound(items: items.reversed(), waiting: page.waiting, missed: page.missed) }
            after = page.next
        }
    }

    // MARK: Before the start

    private func change() {
        round += 1
        (offer, note) = (nil, nil)
    }

    /// False when it is one too many.
    @discardableResult public func toggle(_ item: ShelfItem) -> Bool {
        if let index = picked.firstIndex(where: { $0.kind == item.kind && $0.id == item.id }) {
            picked.remove(at: index)
        } else {
            guard picked.count < most else { return false }
            picked.append(item)
        }
        change()
        return true
    }
    public func has(_ item: ShelfItem) -> Bool { picked.contains { $0.kind == item.kind && $0.id == item.id } }
    public var tooMany: String {
        isPhone && (capability?.materials ?? 50) > Self.phoneMaterials
            ? "手机上一次最多选\(most)篇。资料更多时，请用iPad或Mac发起。" : "一次最多选\(most)篇。"
    }

    private var asked: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The names to follow, as the service reads them.
    public var names: [String] {
        var seen = Set<String>()
        return asked.split(whereSeparator: { "\n，,、；;".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { (2...60).contains($0.unicodeScalars.count) && seen.insert($0).inserted }.prefix(20).map(\.self)
    }
    public var canPrepare: Bool {
        guard !busy, uncertain == nil, !asked.isEmpty, asked.unicodeScalars.count <= 2000 else { return false }
        return kind == .topic ? entry == .ready && !picked.isEmpty && picked.count <= most : canTrack && !names.isEmpty
    }
    /// The articles that the offer leaves out.
    public var left: [ShelfItem] {
        let usable = Set(offer?.usable.map(\.material) ?? [])
        return offer == nil ? [] : picked.filter { !usable.contains($0.materialName) }
    }

    /// Asks what it costs. It starts nothing.
    public func prepare() async {
        guard canPrepare, kind == .topic else { return }
        (busy, note, offer) = (true, nil, nil)
        let mine = round
        defer { busy = false }
        do {
            let found = try await service.prepareResearch(picked.map(\.materialName), question: asked)
            guard mine == round else { return }
            offer = found
            if !found.canStart { note = Self.useless(found) }
        } catch is CancellationError {
        } catch { if mine == round { note = Self.words(error) } }
    }

    /// The person agreed to what is shown. True once the service has it.
    public func start() async -> Bool {
        if let uncertain { return await send(uncertain, agreed) }
        guard canPrepare, let state, let place = ResearchTask.Place(rawValue: state.service) else { return false }
        let until = Int64(now().timeIntervalSince1970) + (kind == .topic ? Self.consentDays : Self.trackingDays) * 86_400
        func task(_ materials: [MaterialResult.Source], _ consent: ResearchTask.Consent) -> ResearchTask {
            ResearchTask(id: UUID(), kind: kind, question: kind == .topic ? asked : names.joined(separator: "\n"), place: place,
                         scope: .init(space: state.workspace, member: state.member, materials: materials), consent: consent)
        }
        if kind == .tracking { return await send(task([], .init(usesCloudModel: false, limit: 0, until: until)), nil) }
        guard let shown = offer, shown.canStart else { return false }
        busy = true
        let mine = round
        do {
            // An article or the model may have changed while the person was reading. Then they are asked again.
            let current = try await service.prepareResearch(picked.map(\.materialName), question: asked)
            busy = false
            guard mine == round else { return false }
            guard current.asks(theSameAs: shown) else {
                offer = current
                note = current.canStart ? "资料、模型或费用刚刚有变化，请按下面的新内容再确认一次。" : Self.useless(current)
                return false
            }
        } catch {
            busy = false
            if mine == round { note = Self.words(error) }
            return false
        }
        return await send(task(shown.usable, .init(usesCloudModel: true, limit: shown.most, until: until)), shown.model)
    }

    private func send(_ task: ResearchTask, _ model: CloudResearchCapability.Model?) async -> Bool {
        guard !busy else { return false }
        (busy, note) = (true, nil)
        defer { busy = false }
        do {
            _ = try await service.startResearch(task, model: model)
        } catch {
            switch error as? ReadingProblem {
            // The service looked at the task and did not take it. A known task is answered before any of this.
            case .refused(_, let reason?)? where reason.hasPrefix("research_") || ["model_unavailable", "price_unknown"].contains(reason):
                // What was shown is no longer what would happen.
                (uncertain, offer, note) = (nil, nil, Self.words(error))
            case .unreachable?, .certificate?, .expired?: note = Self.words(error)
            case .refused(let status, _)? where status < 500: note = Self.words(error)
            default:
                (uncertain, agreed) = (task, model)
                note = "没有收到答复，不知道有没有开始。再试一次不会重复发起，也不会重复花钱。"
            }
            return false
        }
        (uncertain, question, picked) = (nil, "", [])
        change()
        await load()
        return true
    }

    // MARK: Words

    private static func useless(_ offer: CloudResearchOffer) -> String {
        offer.usable.isEmpty ? "所选资料都不能用于研究。可以用的是你自己的文章和节目，不包括别人共享的。"
            : "所选资料里没有可用的段落。单个段落超过1.2万字时用不上，请先给原文分段。"
    }

    /// Rounded up, so that it is never less than what may be spent.
    public nonisolated static func dollars(_ amount: Int64) -> String {
        let cents = (max(0, amount) + 9_999) / 10_000
        return cents % 100 == 0 ? "\(cents / 100)美元" : String(format: "%d.%02d美元", Int(cents / 100), Int(cents % 100))
    }

    public static func words(_ error: Error) -> String {
        switch error as? ReadingProblem {
        case .unreachable: "连不上服务，请检查网络后重试。"
        case .lost: "没有收到完整答复，请重试。"
        case .certificate, .wrongService: "服务与配对时不一致，已停止连接。"
        case .expired: "这台设备的授权已到期，请重新配对。"
        case .refused(_, "research_disabled"): CloudResearchEntry.off.words!
        case .refused(_, "model_unavailable"): CloudResearchEntry.model.words!
        case .refused(_, "price_unknown"): CloudResearchEntry.price.words!
        case .refused(_, "too_large"): "所选资料太长，一次最多读40万字。请少选几篇。"
        case .refused(_, "daily_limit"): "每天的费用上限不够做这项研究。请换一个便宜些的模型，或请管理员调高上限。"
        case .refused(_, "research_full"): "进行中的研究已经有20项，请先停止一些再发起。"
        case .refused(_, "research_material"): "有资料刚刚改过或已移除，请重新核对。"
        case .refused(_, "research_model"): "你在服务上选的模型刚刚换过，这次没有开始。请重新核对费用。"
        case .refused(_, "research_consent"): "这次同意已过期，请重新核对后再发起。"
        case .refused(_, "research_stranger"): "账号或空间已变化，请重新打开这个页面。"
        case .refused(_, "storage_limit"): "你的存储空间已满，请联系管理员提高上限。"
        case .refused(404, _): "服务上找不到这一项，它可能已被移除，或服务还没有更新。"
        case .refused(401, _), .refused(403, _): "没有权限，请重新连接这个服务。"
        case .refused(429, _): "请求太频繁，请稍后再试。"
        case .refused(let status, _) where status >= 500: "服务暂时出错，请稍后重试。"
        default: "服务的答复无法读取，请更新Spark后重试。"
        }
    }
}

/// A service as a paired phone asks it.
public struct PairedResearch: CloudResearchService {
    private let reader: ReadingClient, writer: WritingClient
    public init(reader: ReadingClient, writer: WritingClient) { (self.reader, self.writer) = (reader, writer) }

    public func researchState() async throws -> CloudResearchState { try await reader.researchState() }
    public func researchTasks() async throws -> [CloudResearchTask] { try await reader.researchTasks() }
    public func prepareResearch(_ materials: [String], question: String) async throws -> CloudResearchOffer { try await reader.prepareResearch(materials, question: question) }
    public func startResearch(_ task: ResearchTask, model: CloudResearchCapability.Model?) async throws -> ResearchProgress { try await writer.startResearch(task, model: model) }
    public func stopResearch(_ id: UUID) async throws -> ResearchProgress { try await writer.stopResearch(id) }
    public func researchFindings(_ id: UUID, after: Int) async throws -> CloudResearchFindings { try await reader.researchFindings(id, after: after) }
    public func researchShelf(query: String, after: String) async throws -> ShelfPage { try await reader.shelf(query: query, after: after, filter: ShelfFilter(owned: .mine)) }
}

public struct CloudResearchList: Decodable, Sendable { public let items: [CloudResearchTask] }

public extension ShelfItem {
    /// How research and tracking name it, on every client and service.
    var materialName: String { kind == .job ? "job:" + id : id }
}

public extension ResearchTask {
    /// As the service takes it.
    func payload(_ model: CloudResearchCapability.Model?) throws -> [String: Any] {
        var payload = ["task": try JSONSerialization.jsonObject(with: JSONEncoder().encode(self))]
        if let model { payload["model"] = ["provider": model.provider, "name": model.name] }
        return payload
    }
}
