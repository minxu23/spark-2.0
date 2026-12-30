import SparkCore
import SparkMobile
import SwiftUI

/// Only complete text shares are eligible for this preview. Links, attachments
/// and previously submitted items keep their existing confirmation flows.
struct MorningIntake: View {
    let connection: Connection
    let inbox: Inbox
    @Environment(MobileSession.self) private var session
    @Environment(Place.self) private var place
    @Environment(SparkChrome.self) private var chrome
    @Environment(\.scenePhase) private var phase
    @State private var batch = [InboxItem]()
    @State private var receipts = [UUID: String]()
    @State private var confirming = false
    @State private var saving = false
    @State private var failed = false
    @State private var sync = false
    @State private var service: Connection.ID?

    private var active: Bool { phase == .active && session.current === connection && connection.isLocal }
    private var remaining: [InboxItem] { batch.filter { receipts[$0.id] == nil } }
    private var complete: Bool { !batch.isEmpty && remaining.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            StudyLabel(text: complete ? "书架 · 已收录" : "收录预览 · 本机资料库", tone: complete ? .signal : .accent)
            if batch.isEmpty {
                StudyTitle(text: "收录新资料")
                Text("可以粘贴链接、添加正文或选择文件。已在书架中的研究资料无需重复收录。")
                    .font(.callout).lineSpacing(8)
            } else {
                StudyTitle(text: complete ? "已核对 \(Set(receipts.values).count) 份入库资料" : "有 \(remaining.count) 份资料待收录")
                Text(complete ? "已按资料 ID 核对入库结果。是否属于同一观测，还需核对引用依据。" : "核对下方内容后，再确认收录到本机资料库。")
                    .font(.callout).foregroundStyle(Color.tone(.muted)).lineSpacing(8)
                ForEach(batch) { item in
                    let source = item.address.flatMap { URL(string: $0)?.host } ?? item.kindTitle
                    VStack(alignment: .leading, spacing: 7) {
                        StudyLabel(text: receipts[item.id] != nil ? source + " · 已入库" : source)
                        Text(verbatim: item.title).font(.body.weight(.medium))
                        Text(verbatim: item.text).passageFace().lineLimit(3).lineSpacing(5)
                    }.padding(.leading, 16).overlay(alignment: .leading) { Color.tone(.rule).frame(width: 3) }
                }
            }
            if failed { FormWords("部分资料尚未确认入库。已收到回执的资料不会再次提交，请到待提交列表核对其余内容。") }
            StudyActions {
                if !remaining.isEmpty && !failed {
                    Button(saving ? "正在收录…" : "收录这 \(remaining.count) 份") {
                        service = session.connection?.id
                        sync = session.librarySync?.isOn == true
                        confirming = true
                    }.buttonStyle(StudyAction()).disabled(saving || !active)
                } else if !complete {
                    Button("收录新资料") { chrome.sheet = .capture }.buttonStyle(StudyAction())
                }
                Button("在书架中查看") { place.open(ShelfFilter()) }.buttonStyle(RoomyButton())
            }
        }
        .onAppear {
            guard active, batch.isEmpty else { return }
            inbox.reload()
            batch = Array(inbox.items.lazy.filter {
                $0.submission == nil && $0.shared == true && !$0.staysHere && $0.files.isEmpty &&
                    !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }.prefix(2))
        }
        .confirmationDialog("确认收录所列资料？", isPresented: $confirming, titleVisibility: .visible) {
            Button("确认收录") {
                guard active, !saving else { return }
                saving = true
                Task { await collect() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(sync ? "资料库同步已开启，资料也会同步到已连接的服务。" : "只保存到本机资料库。")
        }
    }

    private func collect() async {
        defer { saving = false }
        for item in remaining {
            inbox.reload()
            guard active, !Task.isCancelled, session.connection?.id == service,
                  (session.librarySync?.isOn == true) == sync,
                  inbox.items.first(where: { $0.id == item.id }) == item,
                  let id = await session.collectWithReceipt(item.id, from: inbox),
                  active, session.connection?.id == service,
                  let document = try? await connection.client.reader(kind: .doc, id: id),
                  document.id == id, !document.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  active, session.connection?.id == service else { failed = true; return }
            receipts[item.id] = id
        }
    }
}
