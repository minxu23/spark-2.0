import ImageIO
import SwiftUI

/// Scan, choose, confirm. Nothing runs on a schedule.
@MainActor
struct CleanupPanel: View {
    let workspace: Workspace
    let location: LibraryLocation
    private let history: CleanupHistory
    @Environment(ReaderPreferences.self) private var prefs
    @State private var scan: CleanupScan?
    @State private var chosen = Set<String>()
    @State private var merging = Set<String>()
    @State private var reports: [CleanupReport]
    @State private var kept: [String: String]
    @State private var work: Task<Void, Never>?
    @State private var cleaning = false
    @State private var confirming = false
    @State private var message = ""

    init(workspace: Workspace, location: LibraryLocation, defaults: UserDefaults = .standard) {
        self.workspace = workspace
        self.location = location
        history = CleanupHistory(location, defaults: defaults)
        _reports = State(initialValue: history.reports)
        _kept = State(initialValue: history.kept)
    }

    /// Texts that Spark 1.0 could not store lie outside the library and may still name a picture.
    private static var outside: [URL] {
        [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".spark/note-conflicts", isDirectory: true)]
    }

    /// The folder above holds texts that this library cannot see.
    private var partial: Bool {
        location.folder.lastPathComponent == "Spark"
    }

    private var ready: Bool { work == nil && workspace.jobs?.accepts(location) == true }

    var body: some View {
        Group {
            Section {
                Text("只检查 attachments 文件夹里的图片。扫描不改动任何文件，移走的图片都进 macOS 废纸篓，可以放回原处。")
                if partial {
                    Text("当前只打开了 Spark 文件夹，看不到同级文件夹里的引用。请用 ⌘O 打开上一层文件夹后再清理。").foregroundStyle(Theme.gold)
                } else {
                    Text("还在用 Spark 1.0 时，请先等手机和 1.0 同步完成，再开始扫描。").foregroundStyle(Theme.muted)
                }
                HStack {
                    Button(scan == nil ? "开始扫描" : "重新扫描", action: start).disabled(!ready || partial)
                        .accessibilityIdentifier("cleanup.scan")
                    if let work {
                        ProgressView().controlSize(.small)
                        Text(cleaning ? "正在复核并移走…" : "正在扫描…")
                        Spacer()
                        Button("停止") { work.cancel() }
                    }
                }
                if !message.isEmpty { Text(message).textSelection(.enabled).accessibilityIdentifier("cleanup.message") }
            }
            if let scan {
                results(scan)
                if !chosen.isEmpty || !merging.isEmpty { confirmation(scan) }
            }
            if !kept.isEmpty {
                Section("已选择保留") {
                    Text("\(kept.count) 张图片不再提示，内容变化后会重新检查。")
                    Button("恢复提示") {
                        history.kept = [:]
                        kept = [:]
                    }.disabled(work != nil)
                }
            }
            if !reports.isEmpty { past }
        }
        .onDisappear { if !cleaning { work?.cancel() } }
    }

    @ViewBuilder private func results(_ scan: CleanupScan) -> some View {
        Section("扫描结果") {
            Text("检查了 \(scan.all.count) 张图片和 \(scan.texts) 个文件。")
            if !scan.unreadable.isEmpty {
                DisclosureGroup("\(scan.unreadable.count) 个文件读不出来，所以没有能确定的结果") {
                    ForEach(scan.unreadable.prefix(30), id: \.self) { Text(verbatim: $0).font(.caption).textSelection(.enabled) }
                }
            }
            if scan.unused.isEmpty, scan.unsure.isEmpty, scan.copies.isEmpty { Text("没有需要清理的图片。") }
        }
        if !scan.unused.isEmpty {
            Section("没有文件在用 · \(scan.unused.count) 张") {
                ForEach(scan.unused) { picture in choice(picture, note: nil) }
            }
        }
        if !scan.unsure.isEmpty {
            Section("需要你判断 · \(scan.unsure.count) 张") {
                ForEach(scan.unsure) { item in
                    choice(item.picture, note: item.doubt.label + (item.places.isEmpty ? "" : "：" + item.places.prefix(3).joined(separator: "、")
                        + (item.places.count > 3 ? " 等 \(item.places.count) 个文件" : "")))
                }
            }
        }
        if !scan.copies.isEmpty {
            Section("同一文件夹里的重复图片 · \(scan.copies.count) 组") {
                Text("合并后只留一张，文章里的图片链接会改为指向它。").foregroundStyle(Theme.muted)
                ForEach(scan.copies) { group in
                    Toggle(isOn: member(group.id, $merging)) {
                        label(group.kept, "移走 \(group.others.count) 张相同的图片，改动 \(group.texts.count) 篇文章")
                    }.disabled(work != nil)
                }
            }
        }
    }

    private func choice(_ picture: CleanupScan.Picture, note: String?) -> some View {
        HStack {
            Toggle(isOn: member(picture.path, $chosen)) { label(picture, note) }
            Button("保留") {
                kept[picture.path] = picture.digest
                history.kept = kept
                chosen.remove(picture.path)
                scan?.unused.removeAll { $0.path == picture.path }
                scan?.unsure.removeAll { $0.id == picture.path }
            }
            .buttonStyle(.link).accessibilityLabel("保留 " + picture.name)
        }.disabled(work != nil)
    }

    private func label(_ picture: CleanupScan.Picture, _ note: String?) -> some View {
        HStack(spacing: 10) {
            CleanupThumbnail(url: location.folder.appendingPathComponent(picture.path))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: picture.path).lineLimit(2).truncationMode(.middle)
                Text(verbatim: size(picture.size) + (note.map { " · " + $0 } ?? "")).font(.caption).foregroundStyle(Theme.muted)
            }
        }
    }

    private func confirmation(_ scan: CleanupScan) -> some View {
        Section {
            let bytes = chosen.compactMap { scan.picture($0)?.size }.reduce(0, +)
                + scan.copies.filter { merging.contains($0.id) }.flatMap(\.others).reduce(0) { $0 + $1.size }
            if confirming {
                Text("移走前会再查一遍，扫描后有变化的不动。").font(.headline)
                HStack {
                    Button("取消") { confirming = false }
                    Button("移进废纸篓", action: clean).buttonStyle(.borderedProminent).disabled(!ready)
                        .accessibilityIdentifier("cleanup.confirm")
                }
            } else {
                Button("清理已选的内容，约 \(size(bytes))…") { confirming = true }.disabled(!ready)
                    .accessibilityIdentifier("cleanup.review")
            }
        }
    }

    private var past: some View {
        Section("清理记录") {
            ForEach(reports) { report in
                DisclosureGroup {
                    ForEach(report.moved, id: \.path) { Text(verbatim: $0.path).font(.caption).textSelection(.enabled) }
                    ForEach(report.skipped, id: \.path) {
                        Text(verbatim: $0.path + "：" + $0.reason).font(.caption).foregroundStyle(Theme.muted).textSelection(.enabled)
                    }
                } label: {
                    Text(report.date.formatted(date: .abbreviated, time: .shortened) + " · " + summary(report))
                }
            }
        }
    }

    private func summary(_ report: CleanupReport) -> String {
        "移走 \(report.moved.count) 张，\(size(report.bytes))" + (report.rewritten > 0 ? "，改动 \(report.rewritten) 篇文章" : "")
            + (report.skipped.isEmpty ? "" : "，\(report.skipped.count) 项没有处理")
    }

    private func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }

    private func member(_ id: String, _ set: Binding<Set<String>>) -> Binding<Bool> {
        Binding { set.wrappedValue.contains(id) } set: { on in
            if on { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
            confirming = false
        }
    }

    private func start() {
        guard ready else { return }
        message = ""
        confirming = false
        work = Task {
            defer { work = nil }
            await look()
        }
    }

    private func look() async {
        do {
            let found = try await DataCleanup.scan(location, also: Self.outside, kept: kept)
            try Task.checkCancellation()
            scan = found
            chosen = Set(found.unused.map(\.path))
            merging = []
        } catch is CancellationError { message = "已停止扫描，没有改动文件。" } catch {
            message = "扫描没有完成，没有改动文件。" + error.localizedDescription
        }
    }

    private func clean() {
        guard ready, let seen = scan, let jobs = workspace.jobs, let library = workspace.local else { return }
        confirming = false
        message = ""
        cleaning = true
        // Holds the library, so that no other task writes meanwhile.
        jobs.busy = true
        work = Task {
            do {
                let report = try await DataCleanup.clean(location, seen: seen, pictures: chosen, copies: merging, also: Self.outside,
                                                         permits: { await MainActor.run { jobs.service.permits(location) && workspace.jobs === jobs } })
                reports = [report] + reports
                history.reports = reports
                message = summary(report) + "。"
                scan = nil
                chosen = []
                merging = []
                // Also after stopping, because texts may have changed.
                let location = location
                let fresh = try await Task { try await LocalLibrary.load(LocalLibrary.scan(location), replacing: library) }.value
                if workspace.jobs === jobs { workspace.reload(fresh) }
            } catch is CancellationError { message = "已停止。请重新扫描查看现状。" } catch {
                message = (message.isEmpty ? "清理没有完成。" : message) + error.localizedDescription
            }
            jobs.busy = false
            cleaning = false
            work = nil
        }
    }
}

private struct CleanupThumbnail: View {
    let url: URL
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 2).resizable().scaledToFit() }
            else { Image(systemName: "photo").foregroundStyle(Theme.muted) }
        }
        .frame(width: 44, height: 44).accessibilityHidden(true)
        .task(id: url) {
            let url = url
            image = await Task.detached(priority: .utility) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 88
                ] as CFDictionary)
            }.value
        }
    }
}
