import SwiftUI

struct LibraryConflictComparison: View {
    let title: String
    let original: String
    let disk: Result<String, Error>
    let draft: String
    let marks: [ReviewExtract]
    let canSave: Bool
    let error: String
    let later: () -> Void
    let keepBoth: () -> Void

    private var annotations: [ReviewExtract] { marks.filter { $0.label != "读后感" } }
    private var unmatched: Int {
        guard case let .success(text) = disk else { return 0 }
        return annotations.count { mark in
            mark.text.isEmpty || mark.count != 1 ||
                original.ranges(of: mark.text).count != 1 || text.ranges(of: mark.text).count != 1
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("核对两个版本").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(title + " · 磁盘文件已更新，本机有未写回的草稿。")
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 12) {
                version("本机草稿", .success(draft))
                version("磁盘新版", disk)
            }
            if unmatched > 0 {
                Label("\(unmatched) 处划线或批注无法在新版唯一定位。磁盘新版会保持原样。", systemImage: "exclamationmark.circle")
                    .foregroundStyle(Theme.gold)
            }
            DisclosureGroup("查看编辑前原文与批注（\(marks.count) 处）") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: original)
                        ForEach(marks.indices, id: \.self) { index in
                            let mark = marks[index]
                            Text(mark.label + " · " + mark.text)
                            if !mark.comment.isEmpty { Text(verbatim: mark.comment) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.frame(height: 128)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("稍后处理", action: later).keyboardShortcut(.cancelAction)
                Button("保留两份", action: keepBoth).buttonStyle(.borderedProminent)
                    .disabled(!canSave || (try? disk.get()) == nil)
                    .help("将本机草稿另存为 Markdown 副本")
            }
        }.padding(24).frame(width: 810).background(Theme.paper)
    }

    private func version(_ heading: String, _ text: Result<String, Error>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(heading).font(.headline).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    switch text {
                    case let .success(raw):
                        let preview = Self.preview(raw)
                        if preview.body.allSatisfy(\.isWhitespace) {
                            Text("此版本没有正文。").foregroundStyle(.secondary)
                        } else {
                            Text(verbatim: String(preview.body)).textSelection(.enabled)
                        }
                        if let metadata = preview.metadata {
                            DisclosureGroup("查看原始元数据") {
                                Text(verbatim: String(metadata))
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                        }
                    case let .failure(readError):
                        Label("无法读取磁盘新版", systemImage: "exclamationmark.circle")
                            .foregroundStyle(Theme.gold)
                        Text(verbatim: readError.localizedDescription)
                            .foregroundStyle(.secondary).textSelection(.enabled)
                        Text("请稍后重新打开版本对照。").foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 220)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.sidebar, in: .rect(cornerRadius: 10))
    }

    private static func preview(_ raw: String) -> (body: Substring, metadata: Substring?) {
        var rest = raw[...]
        if rest.first == "\u{FEFF}" { rest = rest.dropFirst() }
        let opening = rest.prefix { !$0.isNewline }
        guard opening == "---" else { return (raw[...], nil) }
        rest = rest[opening.endIndex...].dropFirst()
        var hasField = false
        while !rest.isEmpty {
            let line = rest.prefix { !$0.isNewline }
            rest = rest[line.endIndex...].dropFirst()
            if line == "---", hasField {
                return (rest, raw[..<rest.startIndex])
            }
            // Ambiguous or incomplete headers stay visible as ordinary text.
            if line.allSatisfy(\.isWhitespace) || line.hasPrefix("#") { continue }
            if hasField, line.first?.isWhitespace == true { continue }
            guard line.firstMatch(of: #/^[A-Za-z_][A-Za-z0-9_-]*:(?:[ \t]|$)/#) != nil else {
                break
            }
            hasField = true
        }
        return (raw[...], nil)
    }
}
