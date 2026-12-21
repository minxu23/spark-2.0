import AppKit
import SwiftUI

@MainActor
struct LibraryPortabilityPanel: View {
    let workspace: Workspace
    let location: LibraryLocation

    private struct Preview: Identifiable {
        enum Action {
            case export
            case merge(source: LibraryLocation, plan: LibraryPortability.ImportPlan)
        }

        let id = UUID()
        let contents: LibraryPortability.Contents
        let action: Action

        var importing: Bool {
            if case .merge = action { return true }
            return false
        }
    }

    @State private var preview: Preview?
    @State private var confirmed = Set<LibraryPortability.Definition>()
    @State private var message = ""

    var body: some View {
        Section("迁移资料库身份与订阅") {
            Text("可将资料库 UUID 和可迁移的订阅定义保存到单独的新文件夹。迁移包为可读 JSON，保存前可核对地址。")
            Button("预览迁移包导出…", action: prepareExport)
                .accessibilityIdentifier("libraryPortability.export")
            Button("选择迁移包并预览…", action: prepareImport)
                .accessibilityIdentifier("libraryPortability.import")
            if !message.isEmpty { Text(message).textSelection(.enabled) }
        }
        .sheet(item: $preview) { preview in review(preview) }
    }

    private func review(_ item: Preview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(item.importing ? "预览合并订阅" : "预览迁移包").font(.title2)
            LabeledContent("资料库 UUID", value: item.contents.identity.uuid.uuidString)
                .textSelection(.enabled)
            switch item.action {
            case .export:
                Text("逐项核对完整地址。仅勾选你确认可公开分享的来源，导出文件只包含勾选的订阅。")
                LabeledContent("将导出的订阅", value: "\(confirmed.count) / \(item.contents.definitions.count)")
                rows(item.contents.definitions, requiresConfirmation: true)
            case .merge(_, let plan):
                Text("将新增 \(plan.additions.count) 个订阅，保留 \(plan.duplicates) 个同源订阅。新增订阅的自动刷新和自动下载均关闭。")
                Text(plan.adoptIdentity == nil ? "当前资料库保留自己的 UUID。" : "当前资料库将采用迁移包中的 UUID。")
                rows(plan.additions)
            }
            if item.contents.omitted > 0 {
                Text("已跳过 \(item.contents.omitted) 个订阅。未知子域、其他不符合迁移条件的地址或格式，以及重复订阅均会跳过。")
                    .foregroundStyle(.secondary)
            }
            if !message.isEmpty { Text(message).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { preview = nil }
                    .keyboardShortcut(.cancelAction)
                switch item.action {
                case .export:
                    Button(confirmed.isEmpty ? "选择位置并仅导出 UUID…" : "选择位置并导出已确认来源…") {
                        export(item.contents)
                    }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("libraryPortability.confirmExport")
                case .merge(let source, let plan):
                    Button("确认合并") { merge(item.contents, plan: plan, source: source) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!plan.canApply)
                        .accessibilityIdentifier("libraryPortability.confirmImport")
                }
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    @ViewBuilder
    private func rows(_ definitions: [LibraryPortability.Definition], requiresConfirmation: Bool = false) -> some View {
        if !definitions.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(definitions.indices, id: \.self) { index in
                        let row = definitions[index]
                        if requiresConfirmation {
                            Toggle(isOn: confirmation(for: row)) {
                                Text(verbatim: "\(row.kind) · \(row.address)").font(.callout)
                            }
                            .toggleStyle(.checkbox)
                            .accessibilityIdentifier("libraryPortability.publicSource.\(index)")
                        } else {
                            Text(verbatim: "\(row.kind) · \(row.address)")
                                .font(.callout).textSelection(.enabled)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 144)
        }
    }

    private func confirmation(for row: LibraryPortability.Definition) -> Binding<Bool> {
        Binding(get: { confirmed.contains(row) }, set: { checked in
            if checked { confirmed.insert(row) }
            else { confirmed.remove(row) }
        })
    }

    private func state() throws -> LibraryPortabilityState {
        guard workspace.local?.location == location, let jobs = workspace.jobs, jobs.accepts(location),
              let preferences = workspace.journal?.preferences else {
            throw LibraryWriter.Failure("请确认当前资料库可用，并等待正在运行的任务结束。")
        }
        return LibraryPortabilityState(location: location, jobs: jobs, preferences: preferences)
    }

    private func pickFolder(_ instructions: String) throws -> LibraryLocation? {
        let panel = NSOpenPanel()
        panel.message = instructions
        panel.prompt = "选定文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return try LibraryLocation(url)
    }

    private func prepareExport() {
        message = ""
        confirmed = []
        do { preview = try Preview(contents: state().prepareExport(), action: .export) }
        catch { message = error.localizedDescription }
    }

    private func prepareImport() {
        message = ""
        do {
            guard let source = try pickFolder("选择导出的 Spark 资料库迁移文件夹") else { return }
            let contents = try LibraryPortability.read(source)
            preview = try Preview(contents: contents, action: .merge(source: source, plan: state().plan(contents)))
        } catch is DecodingError {
            message = "迁移包格式无效。请选择 Spark 导出的迁移文件夹。"
        } catch { message = error.localizedDescription }
    }

    private func export(_ contents: LibraryPortability.Contents) {
        message = ""
        let approved = confirmed
        do {
            guard let destination = try pickFolder("选择迁移包的存放位置。Spark 会在其中创建新文件夹。") else { return }
            let result = try state().export(contents, confirmed: approved, to: destination)
            preview = nil
            message = "已导出到 \(result.path)"
        } catch { message = error.localizedDescription }
    }

    private func merge(_ contents: LibraryPortability.Contents, plan: LibraryPortability.ImportPlan, source: LibraryLocation) {
        message = ""
        do {
            try state().apply(contents, plan: plan, from: source)
            preview = nil
            message = "已新增 \(plan.additions.count) 个订阅。"
            if plan.adoptIdentity != nil { message += "已采用迁移包中的资料库 UUID。" }
        } catch is DecodingError {
            message = "迁移包格式无效，请重新选择并预览。"
        } catch { message = error.localizedDescription }
    }
}
