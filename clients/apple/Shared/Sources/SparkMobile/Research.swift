import Foundation
import Observation
import SparkCore

/// The research projects that live on this phone, and those of the connected service with the rights that the person has there.
///
/// The rules are in `contracts/api/投资研究.md`. Those of the phone are stored by `PhoneResearch`, which answers in the way
/// of a service. Nothing of a service project is written to this phone, and all of it is gone once the connection ends.
@MainActor @Observable public final class Research {
    /// The judgements of one project that wait for a review.
    public struct Review: Identifiable, Sendable {
        public let id, name: String
        /// The one that has waited longest.
        public let first: ResearchDue
        public let count: Int
        /// All of them, in the order in which they have waited.
        let all: [ResearchDue]
    }

    /// Nil until they were read.
    public private(set) var projects: [ResearchProject]?
    /// One for each project, the one that has waited longest first.
    public private(set) var reviews = [Review]()
    /// All judgements that wait for a review.
    public var dueCount: Int { reviews.reduce(0) { $0 + $1.count } }
    public private(set) var loading = false
    public private(set) var problem: String?

    @ObservationIgnored weak var session: MobileSession?
    @ObservationIgnored private var files = [String: ResearchFile]()
    @ObservationIgnored private var round = 0
    /// New projects whose answer was lost, so that trying again makes no second one.
    @ObservationIgnored private var lost = [String: String]()

    init() {}

    public static func isOnPhone(_ id: String) -> Bool { id.hasPrefix(PhoneResearch.prefix) }

    /// The library of this phone, once it is open.
    var phone: Connection? { session?.local.flatMap { $0.ended ? nil : $0 } }
    /// The connected service, where it opens its projects to phones. Nil once the connection has ended.
    var service: Connection? { session?.connection.flatMap { $0.ended || $0.info.investment?.phone != true ? nil : $0 } }
    /// Where the project with this id is asked for.
    func live(_ id: String) -> Connection? { Self.isOnPhone(id) ? phone : service }
    /// Who the person is in that project.
    func me(_ id: String) -> String { Self.isOnPhone(id) ? PhoneResearch.member : service?.info.member ?? "" }
    /// The names of the places that a new project can be kept in. Only where there are two is there anything to choose.
    public var places: (phone: Bool, service: Bool) { (phone != nil, service != nil) }

    /// Reads the list of projects and what they ask for today. It goes on when the page that asked has closed.
    public func load() async { await Task { await read() }.value }

    private func read() async {
        // The phone first: it answers at once, and its projects show whatever the service does.
        let sources = [phone, service].compactMap(\.self)
        guard !sources.isEmpty else { return }
        round += 1
        var mine = round
        (loading, problem) = (true, nil)
        for connection in sources {
            do {
                let (some, waiting) = try await ask(connection)
                guard mine == round, !connection.ended else { return }
                publish(some, waiting, isPhone: connection.isLocal)
            } catch {
                guard mine == round, !connection.ended else { return }
                if !connection.isLocal, (error as? ReadingProblem)?.hidesContent == true {
                    // Nothing of the service may stay. What the phone itself has was read before.
                    dropService()
                    mine = round
                }
                // What was read from there before stays otherwise.
                problem = Self.message(error)
                await connection.session?.check(error, from: connection)
            }
        }
        // Another reading started meanwhile, or the service is gone.
        guard mine == round else { return }
        loading = false
    }

    private func ask(_ connection: Connection) async throws -> ([ResearchProject], [ResearchAgenda]) {
        async let all = connection.client.researchProjects()
        async let agenda = connection.client.researchAgenda()
        return try await (all, agenda)
    }

    /// Reads the projects of the phone alone, so that what was just written there does not wait for a service.
    func readPhone() async {
        guard let connection = phone, let (some, waiting) = try? await ask(connection) else { return }
        publish(some, waiting, isPhone: true)
    }

    /// The sync with the Mac brought something. The lists and the projects that were read are read again.
    func phoneChanged() async {
        await readPhone()
        for file in files.values where Self.isOnPhone(file.id) && file.contents != nil { await file.load() }
    }

    /// Puts what one of the two places has in the stead of what it had.
    private func publish(_ some: [ResearchProject], _ waiting: [ResearchAgenda], isPhone: Bool) {
        // The person takes part in the others no more, or they were closed.
        let names = Set(some.map(\.id))
        for file in files.values where Self.isOnPhone(file.id) == isPhone && !names.contains(file.id) { file.close(isGone: true) }
        projects = ((projects ?? []).filter { Self.isOnPhone($0.id) != isPhone } + some).sorted { ($0.updated, $0.id) > ($1.updated, $1.id) }
        reviews = (reviews.filter { Self.isOnPhone($0.id) != isPhone }
            + waiting.filter { names.contains($0.id) }.compactMap { one in one.reviews.first.map { Review(id: one.id, name: one.name, first: $0, count: one.reviews.count, all: one.reviews) } })
            .sorted { ($0.first.date, $0.id) < ($1.first.date, $1.id) }
    }

    public func file(_ id: String) -> ResearchFile {
        if let file = files[id] { return file }
        let file = ResearchFile(id, of: self)
        files[id] = file
        return file
    }

    /// Starts a project, on this phone unless the service was chosen. Returns its id, or what went wrong.
    public func create(name: String, kind: String, onService: Bool = false) async -> (id: String?, problem: String?) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isLine(name, 120) else { return (nil, "请填写名称，最多120字。") }
        guard let connection = onService ? service : phone ?? service else { return (nil, Self.gone) }
        let what = connection.identity.service + "\0" + kind + "\0" + name, request = lost[what] ?? UUID().uuidString
        lost[what] = request
        return await Task { () -> (String?, String?) in
            do {
                let id = try await connection.writer.createResearch(request: request, kind: kind, name: name, zone: Self.zone())
                lost[what] = nil
                if connection.isLocal { await readPhone() } else { await load() }
                return (id, nil)
            } catch {
                if !Self.isUncertain(error) { lost[what] = nil }
                await connection.session?.check(error, from: connection)
                return (nil, Self.message(error))
            }
        }.value
    }

    /// The own copy that the service has of the article on the screen, which alone can go into a project.
    public func source(of page: ReaderPage) -> ShelfItem.Key? {
        guard let connection = service, let host = page.connection, !page.isGlance else { return nil }
        if host === connection { return page.document?.owner == connection.info.member ? page.item.key : nil }
        guard host.isLocal, let guests = host.guests, guests.service === connection else { return nil }
        return guests.others(page.item.key).first { key in guests.row(key).map { [.own, .version].contains($0.away) } == true }?.there
    }

    /// The article on the screen as a project of this phone takes it: an article of this phone, or an own one of the service.
    public func phoneSource(of page: ReaderPage) -> ShelfItem.Key? {
        guard let host = page.connection, !page.isGlance else { return nil }
        // Not the words of somebody else that the lists of the phone show from a service.
        if host.isLocal { return [nil, .own, .report, .version].contains(page.item.away) ? page.item.key : nil }
        return page.document?.owner == host.info.member ? page.item.key : nil
    }

    /// Takes away all that came from a service. The pages still hold the files, so these stay and are empty.
    func dropService(_ reason: String? = nil) {
        round += 1
        for file in files.values where !Self.isOnPhone(file.id) { file.close(problem: reason ?? Self.gone) }
        let own = projects?.filter { Self.isOnPhone($0.id) }
        projects = own?.isEmpty == false ? own : nil
        reviews = reviews.filter { Self.isOnPhone($0.id) }
        (loading, problem) = (false, nil)
        lost = [:]
    }

    // MARK: Words

    /// What a change says when somebody else was faster. The latest version is there then.
    public static let conflict = "这项内容刚在别处改过。已读取最新内容，请核对后再保存。"
    static let gone = "与服务的连接已结束。"

    static func isLine(_ text: String, _ limit: Int) -> Bool {
        SparkText.hasVisibleText(text) && text.unicodeScalars.count <= limit && !text.unicodeScalars.contains { CharacterSet.newlines.contains($0) || $0 == "\0" }
    }

    /// The service may have stored it. Only a plain refusal says that it did not.
    static func isUncertain(_ error: Error) -> Bool {
        if case .refused(let status, _) = error as? ReadingProblem { [500, 502, 503, 504].contains(status) } else { true }
    }

    /// The service knows zones by the names of the IANA list only.
    static func zone() -> String {
        let name = TimeZone.current.identifier
        return name.contains("/") && !name.hasPrefix("Etc/") ? name : "Asia/Shanghai"
    }

    static func message(_ error: Error) -> String {
        guard case .refused(let status, let reason) = error as? ReadingProblem else { return MobileSession.message(error) }
        return switch reason {
        case "storage_failed": "没有存进这部手机。请解锁后再试，或检查剩余空间。"
        case "newer_version": "这个项目由更新版本的 Spark 写入，请更新后再打开。"
        case "revision_conflict": conflict
        case "not_responsible": "只有项目负责人或这一项的责任人可以修改。"
        case "read_only": "你在这个项目里只能查看。"
        case "project_readonly": "项目目前没有负责人，只能查看。"
        case "archived": "项目已归档，只能查看。"
        case "duplicate_observation": "这一期已有数值，请核对后更正。"
        case "duplicate_link": "这条证据已经加入过。"
        case "blocking_open": "还有阻断待办没有关闭。"
        case "project_limit", "storage_full": "项目或服务的存储空间已满。"
        case "primary_only": "这个服务不允许在手机上进行这项操作。"
        case "not_owner": "只能加入自己的文章。"
        case "material_restricted": "这条记录用到你无权查看的材料，不能修改。"
        case "material_withdrawn": "原文已撤回。"
        default:
            switch status {
            case 404: "这个项目不可用，它可能已被删除，或你已不再参与。"
            case 403: "这个身份不能使用研究项目。"
            case 400: "服务没有接受这些内容，请检查后重试。"
            default: MobileSession.message(error)
            }
        }
    }
}
