import Foundation
import Observation
import SwiftUI

extension ServiceConnection {
    struct ArchiveEntry: Decodable, Equatable, Identifiable, Sendable {
        let id, owner, title: String
        let rev: Int
        let archived: Bool

        var action: String { archived ? "恢复" : "归档" }
        var versionLabel: String { "编号 \(id) · 版本 \(rev)" }
        var confirmation: String {
            archived ? "恢复后仅自己可见，原共享授权不会恢复。"
                : "归档后会移出正常列表，原共享授权将撤销。"
        }
    }

    private struct ArchiveReceipt: Decodable, Sendable {
        let id: String
        let rev: Int
        let archived: Bool
    }

    func archiveEntries(for account: Info) async throws -> [ArchiveEntry] {
        try await checkArchiveAccount(account)
        var entries = [ArchiveEntry]()
        var after = ""
        while true {
            try Task.checkCancellation()
            // pull includes owned archived entries and returns metadata without fetching the body.
            let page: ListPage<ArchiveEntry> = try await call("pull", ["after":after])
            entries += page.items.filter { $0.owner == account.member }
            guard let next = page.next else { return entries }
            guard next == page.items.last?.id, after.utf8.lexicographicallyPrecedes(next.utf8) else {
                throw Failure(code:400)
            }
            after = next
        }
    }

    func changeArchiveState(_ entry: ArchiveEntry, for account: Info) async throws -> ArchiveEntry {
        guard entry.owner == account.member else { throw Failure(code:404) }
        guard entry.rev > 0, entry.rev < Int.max else { throw Failure(code:400) }
        try await checkArchiveAccount(account)
        try Task.checkCancellation()
        let operation = entry.archived ? "restore" : "archive"
        let result: ArchiveReceipt = try await call(operation, ["id":entry.id, "rev":entry.rev])
        guard result.id == entry.id, result.rev == entry.rev + 1, result.archived != entry.archived else {
            throw Failure(code:400)
        }
        return ArchiveEntry(id:entry.id, owner:entry.owner, title:entry.title, rev:result.rev, archived:result.archived)
    }

    private func checkArchiveAccount(_ expected: Info) async throws {
        guard expected.role != "guest" else { throw Failure(code:403) }
        let current = try await capabilities()
        guard current.workspace == expected.workspace, current.service == expected.service,
              current.member == expected.member, current.role != "guest" else { throw Failure(code:403) }
    }
}

@MainActor @Observable
final class ServiceArchive {
    typealias Entry = ServiceConnection.ArchiveEntry

    let link: ServiceLink
    private(set) var entries = [Entry]()
    private(set) var loaded = false
    private(set) var busy = false
    private(set) var message = ""
    private var needsRefresh = Set<String>()

    init(link: ServiceLink) { self.link = link }

    func canConfirm(_ entry: Entry) -> Bool { !busy && !needsRefresh.contains(entry.id) }

    func reload() async {
        guard !busy else { return }
        busy = true
        message = ""
        defer { busy = false }
        do {
            entries = try await link.api.archiveEntries(for:link.info)
            needsRefresh.removeAll()
            loaded = true
        } catch {
            if !clearIfUnauthorized(error) { message = error.localizedDescription }
        }
    }

    func confirm(_ entry: Entry) async {
        guard canConfirm(entry), let index = entries.firstIndex(of:entry) else { return }
        busy = true
        message = ""
        defer { busy = false }
        do {
            entries[index] = try await link.api.changeArchiveState(entry, for:link.info)
            message = entry.archived ? "已恢复为私有文档，仅自己可见。" : "已归档，原共享授权已撤销。"
        } catch {
            guard !clearIfUnauthorized(error) else { return }
            needsRefresh.insert(entry.id)
            if (error as? ServiceConnection.Failure)?.code == 409 {
                message = "文档版本或归档状态已变化。本次操作未覆盖服务端文档，请刷新后重新确认。"
            } else {
                message = "未能确认\(entry.action)结果，请刷新查看服务端状态。"
            }
        }
    }

    private func clearIfUnauthorized(_ error: Error) -> Bool {
        guard let failure = error as? ServiceConnection.Failure, [401, 403].contains(failure.code) else { return false }
        entries = []
        loaded = false
        message = failure.localizedDescription
        return true
    }
}

@MainActor
struct ServiceArchiveButton: View {
    let link: ServiceLink
    @State private var showing = false

    var body: some View {
        Button("文档归档…") { showing = true }
            .sheet(isPresented:$showing) { ServiceArchiveSheet(link:link) }
    }
}

@MainActor
private struct ServiceArchiveSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var archive: ServiceArchive
    @State private var pending: ServiceArchive.Entry?
    @State private var confirming = false

    init(link: ServiceLink) {
        _archive = State(initialValue:ServiceArchive(link:link))
    }

    var body: some View {
        VStack(alignment:.leading, spacing:12) {
            HStack {
                VStack(alignment:.leading) {
                    Text("我的文档归档").font(.title2.bold())
                    Text(verbatim:archive.link.label).foregroundStyle(.secondary)
                }
                Spacer()
                if archive.busy { ProgressView().controlSize(.small) }
                Button("刷新") { Task { await archive.reload() } }.disabled(archive.busy)
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(archive.busy)
            }
            if archive.loaded && archive.entries.isEmpty {
                Text("当前服务没有自己的文档。").foregroundStyle(.secondary)
            }
            List {
                rows("未归档", archived:false)
                rows("已归档", archived:true)
            }
            if !archive.message.isEmpty {
                Text(verbatim:archive.message).foregroundStyle(.secondary)
            }
        }
        .padding(20).frame(width:560, height:420)
        .interactiveDismissDisabled(archive.busy)
        .task { await archive.reload() }
        .alert("确认\(pending?.action ?? "")文档？", isPresented:$confirming, presenting:pending) { entry in
            Button("取消", role:.cancel) {}
            Button("确认\(entry.action)", role:entry.archived ? nil : .destructive) {
                Task { await archive.confirm(entry) }
            }
        } message: { entry in
            Text(verbatim:"\(entry.title)\n\(entry.versionLabel)\n\n\(entry.confirmation)")
        }
    }

    @ViewBuilder private func rows(_ heading: String, archived: Bool) -> some View {
        let entries = archive.entries.filter { $0.archived == archived }
        if !entries.isEmpty {
            Section(heading) {
                ForEach(entries) { entry in
                    HStack {
                        VStack(alignment:.leading) {
                            Text(verbatim:entry.title)
                            Text(verbatim:entry.versionLabel).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("\(entry.action)…") {
                            pending = entry
                            confirming = true
                        }.disabled(!archive.canConfirm(entry))
                    }
                }
            }
        }
    }
}
