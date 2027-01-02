import Foundation
import Darwin
import SwiftUI

enum ModelUsage {
    /// Set around the work on one episode, so that its requests are counted for it and for nothing else.
    @TaskLocal static var meter: CostMeter?

    struct Rate: Codable, Sendable {
        let input, output: Decimal // USD per million tokens
        var label: String { "输入 $\(input) · 输出 $\(output) / 百万 token" }
        func charge(_ prompt: Int, _ completion: Int) -> Decimal {
            input * Decimal(prompt) / 1000000 + output * Decimal(completion) / 1000000
        }
    }

    struct Entry: Codable, Identifiable, Sendable {
        let id: UUID
        let date: Date
        let month, key: String
        var amount: Decimal?
        var source: String
        var status: Int?
        var tokens: String?
    }

    struct Book: Codable, Sendable {
        var limit: Decimal?
        var rates: [String:Rate] = [:]
        var entries: [Entry] = []
        func rows(_ month: String) -> [Entry] { entries.filter { $0.month == month } }
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    static func key(_ target: ModelConnection) -> String {
        let endpoint = target.provider == .compatible ? " #" + LibraryWriter.hash(target.base).prefix(16) : ""
        return target.provider.rawValue + endpoint + " · " + target.model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func month(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return String(format: "%04d-%02d", calendar.component(.year, from: date), calendar.component(.month, from: date))
    }

    struct Store: Sendable {
        let directory: URL
        var file: URL { directory.appendingPathComponent("usage.json") }

        // Lock a stable inode because the ledger itself is replaced atomically.
        private func access<T>(write: Bool, _ body: (inout Book) throws -> T) throws -> T {
            let manager = FileManager.default
            try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            let fd = open(directory.appendingPathComponent("usage.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw Failure("无法打开费用锁。") }
            defer { _ = close(fd) }
            guard flock(fd, LOCK_EX) == 0 else { throw Failure("费用账本锁定失败。") }
            defer { _ = flock(fd, LOCK_UN) }
            var book: Book
            do {
                book = try JSONDecoder().decode(Book.self, from: Data(contentsOf: file))
            } catch CocoaError.fileReadNoSuchFile {
                book = Book()
            }
            let result = try body(&book)
            if write { try JSONEncoder().encode(book).write(to: file, options: .atomic) }
            return result
        }

        func read() throws -> Book { try access(write: false) { $0 } }
        func update<T>(_ body: (inout Book) throws -> T) throws -> T {
            try access(write: true, body)
        }

        func local(_ model: String, date: Date = Date()) throws {
            try update {
                $0.entries.append(Entry(id: UUID(), date: date, month: month(date),
                    key: key(.init(provider: .local, model: model)), amount: 0, source: "本地"))
            }
        }

        func perform(_ target: ModelConnection, request: URLRequest, id: UUID = UUID(), date: Date = Date(),
                     send: (URLRequest) async throws -> (Data, Int)) async throws -> (Data, Int) {
            try Task.checkCancellation()
            if target.provider == .local {
                ModelUsage.meter?.add(0)
                try local(target.model, date: date)
                return try await send(request)
            }
            // Counted before anything goes out, against what was said for the episode in hand.
            try CallBudget.current?.take()
            let name = key(target), period = month(date)
            let payload = request.httpBody ?? Data()
            let params = object(payload)
            let maximum = count(params["max_completion_tokens"] ?? params["max_tokens"])
            let rate: Rate? = try update { book in
                let price = book.rates[name] ?? reference(target)
                let reserve = maximum.flatMap { n in
                    n > 0 ? price?.charge(payload.count + 64, n) : nil
                }
                if let limit = book.limit {
                    guard let reserve, reserve > 0 else {
                        throw Failure("请先设置模型单价并指定输出 token 上限。")
                    }
                    let rows = book.rows(period)
                    guard rows.allSatisfy({ $0.amount != nil }) else {
                        throw Failure("本月有金额未知的调用，无法核实剩余预算。")
                    }
                    guard rows.compactMap(\.amount).reduce(0,+) + reserve <= limit else {
                        throw Failure("本月剩余预算不足，已停止发送。")
                    }
                }
                book.entries.append(Entry(id: id, date: date, month: period, key: name,
                                          amount: reserve, source: "预留"))
                return price
            }
            // Whatever comes back, what the ledger says for this request counts for the episode in hand.
            defer { if let meter = ModelUsage.meter { meter.add((try? read())?.entries.last { $0.id == id }?.amount) } }
            // No lock across await. Interrupted processes leave the reservation intact.
            let response: (Data, Int)
            do { response = try await send(request) }
            catch {
                try? update { book in
                    if let i = book.entries.firstIndex(where: { $0.id == id }) {
                        book.entries[i].source = "发送失败 · 保留预留"
                    }
                }
                throw error
            }
            let usage = object(response.0)["usage"] as? [String:Any] ?? [:]
            let input = count(usage["prompt_tokens"] ?? usage["input_tokens"])
            let output = count(usage["completion_tokens"] ?? usage["output_tokens"])
            let reported = number(usage["cost"])
            let success = (200..<300).contains(response.1)
            try update { book in
                guard let index = book.entries.firstIndex(where: { $0.id == id }) else {
                    throw Failure("未找到费用预留记录。")
                }
                var row = book.entries[index]
                row.status = response.1
                var estimate: Decimal?
                if let input, let output {
                    row.tokens = "输入\(input) · 输出\(output)"
                    if let rate, input + output > 0,
                       let creation = count(usage["cache_creation_input_tokens"] ?? 0),
                       let read = count(usage["cache_read_input_tokens"] ?? 0) {
                        estimate = rate.charge(input + 2 * creation + read, output)
                    }
                }
                // Third-party gateways can return zero or omit billable tokens.
                // Never release their reservation based on an unverified discount.
                if target.provider == .compatible {
                    let upper = [row.amount, reported, estimate].compactMap { $0 }.max()
                    row.amount = upper == 0 ? nil : upper
                    row.source = "兼容接口 · 保守估算"
                } else if response.1 == 400 || response.1 == 422, reported == nil, estimate == nil {
                    // The service refused the request itself, so no model ran.
                    row.amount = 0
                    row.source = "请求被拒 · 未计费"
                } else if let actual = reported ?? estimate {
                    row.amount = success ? actual : max(actual, row.amount ?? 0)
                    row.source = success ? (reported == nil ? "按 token 估算" : "服务商报价") : "失败 · 保守计费"
                } else {
                    row.source = success ? "用量不全或缺价 · 保留预留" : "失败 · 保留预留"
                }
                book.entries[index] = row
            }
            return response
        }
    }

    static func object(_ data: Data) -> [String:Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String:Any] ?? [:]
    }

    static func number(_ raw: Any?) -> Decimal? {
        let text: String
        if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            text = n.stringValue
        } else if let s = raw as? String { text = s }
        else { return nil }
        guard text.wholeMatch(of: /[0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?/) != nil,
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
              value >= 0, value <= 1000000000 else { return nil }
        return value
    }

    static func count(_ raw: Any?) -> Int? {
        guard let n = number(raw) else { return nil }
        let result = NSDecimalNumber(decimal: n).intValue
        return Decimal(result) == n ? result : nil
    }

    /// The person's own price for a model, or the one that is known for it.
    static func rate(_ target: ModelConnection) -> Rate? { (try? store.read())?.rates[key(target)] ?? reference(target) }

    static let store = Store(directory: URL.applicationSupportDirectory
        .appendingPathComponent("SparkMac/ModelUsage", isDirectory: true))

    /// `id` names the entry in the ledger, for a caller that wants to know what this one request cost.
    static func perform(_ target: ModelConnection, request: URLRequest, id: UUID = UUID(),
                        send: (URLRequest) async throws -> (Data, Int)) async throws -> (Data, Int) {
        do { return try await store.perform(target, request: request, id: id, send: send) }
        catch let issue as Failure { throw LibraryWriter.Failure(issue.message) }
    }

    static func recordLocal(_ model: String) { meter?.add(0); try? store.local(model) }

    static func priceLabel(_ target: ModelConnection, ledger: Store = store) -> String {
        if target.provider == .local { return "本地 · 免费" }
        if let manual = (try? ledger.read())?.rates[key(target)] { return "自定 · " + manual.label }
        if let rate = reference(target) { return "参考 · " + rate.label }
        return "未定价 · 可在用量与费用中设置"
    }
}

struct UsagePanel: View {
    var ledger = ModelUsage.store
    var changed: () -> Void = {}
    @State private var book = ModelUsage.Book()
    @State private var budget = ""
    @State private var provider = ModelService.router
    @State private var model = ""
    @State private var input = ""
    @State private var output = ""
    @State private var message = ""
    @State private var period = ModelUsage.month(Date())

    private func reload() {
        do {
            book = try ledger.read()
            budget = book.limit.map { String(describing: $0) } ?? ""
            message = ""
        } catch { message = "无法读取费用账本。" }
    }

    private func save(_ change: (inout ModelUsage.Book) throws -> Void) {
        do {
            try ledger.update(change)
            changed()
            reload()
        } catch { message = error.localizedDescription }
    }

    var body: some View {
        let rows = book.rows(period)
        let total = rows.compactMap(\.amount).reduce(Decimal.zero,+)
        let unknown = rows.filter { $0.amount == nil }.count
        let periods = Set(book.entries.map(\.month) + [period, ModelUsage.month(Date())])
        VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("用量统计").fontWeight(.medium).fixedSize()
                    Spacer()
                    Picker("月份", selection: $period) {
                        ForEach(periods.sorted(by: >), id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().secondaryPicker().frame(width:116)
                    Button("刷新", action: reload).fixedSize()
                }
                Text("\(rows.count)次调用 · 已知费用及预留 $\(String(describing: total)) · 金额未知\(unknown)次")
                    .foregroundStyle(Theme.accent)
                HStack {
                    Text("月预算（美元）").fixedSize()
                    TextField("月预算", text: $budget, prompt:Text("留空不限，0停用云端")).labelsHidden().textFieldStyle(.roundedBorder)
                    Button("保存预算") {
                        save { ledger in
                            if budget.isEmpty { ledger.limit = nil }
                            else if let value = ModelUsage.number(budget) { ledger.limit = value }
                            else { throw ModelUsage.Failure("请输入非负金额。") }
                        }
                    }
                }
                Text("上限每月沿用。按请求字节数加64和最大输出量预留，实际收费可能超出估算。启用上限后，缺价或当月有未知金额时暂停云端调用。")
                    .font(.caption).foregroundStyle(Theme.muted)
                Divider()
                DisclosureGroup("自定义单价 · 美元 / 百万 token") {
                VStack(alignment:.leading, spacing:8) {
                HStack {
                    Picker("服务", selection: $provider) {
                        ForEach(ModelService.allCases.filter { $0 != .local }, id: \.rawValue) {
                            Text($0.rawValue).tag($0)
                        }
                    }.labelsHidden().secondaryPicker().frame(width:116)
                    TextField("完整模型名称", text: $model, prompt: Text("完整模型名称")).labelsHidden().textFieldStyle(.roundedBorder)
                }
                HStack {
                    TextField("输入单价", text: $input, prompt:Text("输入单价")).labelsHidden().textFieldStyle(.roundedBorder)
                    TextField("输出单价", text: $output, prompt:Text("输出单价")).labelsHidden().textFieldStyle(.roundedBorder)
                    Button("保存单价") {
                        save { ledger in
                            guard provider != .compatible || (try? CompatibleEndpoint.validate(CompatibleEndpoint.current)) != nil else { throw ModelUsage.Failure("请先保存兼容接口地址。") }
                            guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                  let a = ModelUsage.number(input), a > 0,
                                  let b = ModelUsage.number(output), b > 0 else {
                                throw ModelUsage.Failure("请填写模型名称和两项正数单价。")
                            }
                            ledger.rates[ModelUsage.key(.init(provider: provider, model: model))] = .init(input: a, output: b)
                        }
                    }
                }
                ForEach(book.rates.keys.sorted(), id: \.self) { name in
                    Text(name + " · " + (book.rates[name]?.label ?? ""))
                }
                }
                }
                if !message.isEmpty { Text(message).foregroundStyle(.red) }
                Divider()
                let groups = Dictionary(grouping:rows, by: \.key)
                ForEach(groups.keys.sorted(), id: \.self) { key in
                    let entries = groups[key] ?? []
                    HStack {
                        Text(key).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        let subtotal = entries.compactMap(\.amount).reduce(Decimal.zero,+)
                        Text("\(entries.count)次 · " + (entries.contains { $0.amount == nil } ? "部分费用未知" : "$\(subtotal)"))
                    }.font(.callout)
                }
                DisclosureGroup("最近30次调用") {
                ForEach(rows.suffix(30).reversed()) { row in
                    VStack(alignment: .leading) {
                        Text(row.key + " · " + (row.amount.map { "$\($0)" } ?? "金额未知"))
                        Text([row.date.formatted(), row.source, row.status.map { "HTTP \($0)" }, row.tokens]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                }
            }
        }.foregroundStyle(Theme.ink).buttonStyle(.bordered)
            .onAppear(perform: reload)
    }
}
