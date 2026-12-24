import SwiftUI
import SparkCore
import SparkMobile

struct PersonalReader: Decodable, Sendable {
    struct Mark: Decodable, Equatable, Sendable {
        let section: String
        let paragraph: Int
        let note: String
    }
    let kind, id, body, summary, section: String
    let rev, version, paragraph: Int
    let marks: [Mark]
    var owner: String? = nil

    func lines(_ area: String) -> [String] {
        SparkText.paragraphs(area == "body" ? body : summary)
    }

    func matches(_ origin: ReviewOrigin) -> Bool {
        guard kind == origin.kind, ["doc","job"].contains(kind), id.utf8.elementsEqual(origin.id.utf8),
              rev == origin.rev, version >= 0, version < Int.max, marks.count <= 100 else { return false }
        let counts = ["body":lines("body").count, "summary":lines("summary").count]
        func valid(_ area: String, _ index: Int) -> Bool {
            index >= 0 && index < (counts[area] ?? 0)
        }
        var seen = Set<String>()
        return valid(section, paragraph) && marks.allSatisfy {
            valid($0.section, $0.paragraph) && $0.note.unicodeScalars.count <= 2000 &&
            seen.insert("\($0.section)/\($0.paragraph)").inserted
        }
    }

    func payload(_ area: String, _ index: Int) -> [String:Any] {
        ["kind":kind,"id":id,"rev":rev,"version":version,"section":area,"paragraph":index,
         "marks":marks.map { ["section":$0.section,"paragraph":$0.paragraph,"note":$0.note] as [String:Any] }]
    }

    func confirms(_ old: Self, _ area: String, _ index: Int) -> Bool {
        matches(.init(kind:old.kind,id:old.id,rev:old.rev)) && version == old.version + 1 &&
        section == area && paragraph == index && marks == old.marks
    }
}

struct PersonalFields: Decodable, Equatable, Sendable {
    var starred, later, read: Bool?
    var remark: String?
    var tags: [String]?

    var valid: Bool {
        let values = tags ?? []
        return values.count <= 50 && Set(values).count == values.count &&
            values.allSatisfy { !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && $0.unicodeScalars.count <= 64 } &&
            (remark ?? "").unicodeScalars.count <= 4000
    }

    func changes(from old: Self) -> [String:Any] {
        var result = [String:Any]()
        if starred != old.starred { result["starred"] = starred }
        if later != old.later { result["later"] = later }
        if read != old.read { result["read"] = read }
        if remark != old.remark { result["remark"] = remark }
        if tags != old.tags { result["tags"] = tags }
        return result
    }

    func rebased(from old: Self, onto current: Self) -> Self {
        var value = current
        if starred != old.starred { value.starred = starred }
        if later != old.later { value.later = later }
        if read != old.read { value.read = read }
        if remark != old.remark { value.remark = remark }
        if tags != old.tags { value.tags = tags }
        return value
    }
}

struct RemotePersonal: View {
    let link: ServiceLink
    let origin: ReviewOrigin
    let drafts: PublicationDrafts
    @State private var presented = false

    var body: some View {
        if link.info.continuity?.version == 1 && ["owner","member"].contains(link.info.role) {
            Button("阅读与标记") { presented = true }
                .sheet(isPresented:$presented) {
                    PersonalSheet(link:link,origin:origin,composer:drafts.composer(for:link))
                        .id(link.connectionSession.uuidString + "/\(origin)")
                }
                .onChange(of:link.connectionSession) { presented = false }
                .onChange(of:origin) { presented = false }
                .onDisappear { presented = false }
        }
    }
}

struct PersonalAccess: Decodable, Sendable {
    struct Features: Decodable, Sendable { let version: Int; let personal: Bool }
    let version: Int
    let workspace, member, service, role: String
    let paired: Bool
    let continuity: Features
    func accepts(_ info: ServiceConnection.Info) -> Bool {
        version == 1 && continuity.version == 1 && continuity.personal &&
        info.continuity?.version == 1 && workspace == info.workspace &&
        member.utf8.elementsEqual(info.member.utf8) && service == info.service &&
        paired == info.paired && role == info.role && ["owner","member"].contains(role)
    }
}

struct PersonalStateReply: Decodable, Sendable {
    // Non-position fields survive revisions. Only reader supplies anchors.
    let version: Int
    let fields: PersonalFields
    /// The revision that the places of the marks belong to. Older services leave it out.
    let rev: Int?
    let marks: [String:ExactMark]
    /// Another value after each restore of the service from a backup.
    let restored: String?

    init(version: Int, fields: PersonalFields, rev: Int? = nil, marks: [String:ExactMark] = [:], restored: String? = nil) {
        (self.version, self.fields, self.rev, self.marks, self.restored) = (version, fields, rev, marks, restored)
    }

    private enum Keys: String, CodingKey { case version, fields, rev, restored }
    private enum MarkKeys: String, CodingKey { case marksByID }
    /// One mark of a kind this Spark does not know must not hide the others.
    private struct Known: Decodable {
        let mark: ExactMark?
        init(from decoder: Decoder) throws { mark = try? ExactMark(from:decoder) }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy:Keys.self)
        version = try values.decode(Int.self,forKey:.version)
        fields = try values.decode(PersonalFields.self,forKey:.fields)
        rev = try? values.decode(Int.self,forKey:.rev)
        restored = try? values.decode(String.self,forKey:.restored)
        let nested = try values.nestedContainer(keyedBy:MarkKeys.self,forKey:.fields)
        marks = ((try? nested.decode([String:Known].self,forKey:.marksByID)) ?? [:]).compactMapValues(\.mark)
    }
}

struct PersonalSheet: View {
    typealias StateReply = PersonalStateReply
    struct Receipt: Decodable, Sendable { let version: Int }
    enum Action: Equatable { case load, progress, fields }
    enum Invalid: Error { case response }

    let link: ServiceLink
    let origin: ReviewOrigin
    @Bindable var composer: PublicationComposer
    @Environment(\.dismiss) private var dismiss
    @State private var reader: PersonalReader?
    @State private var saved: StateReply?
    @State private var draft = PersonalFields()
    @State private var area = "body"
    @State private var index = 0
    @State private var notice = ""
    @State private var conflict: Action?
    @State private var operation: Task<Void,Never>?
    @State private var closing = false
    @State private var generation = UUID()
    @State private var shared = PublicMarksModel()
    @State private var replacement: PublicationDraft?
    @State private var replacing = false
    @State private var composing = false
    @State private var sharing = ""
    @State private var exact = ExactMarksModel()
    @State private var marking: Task<Void,Never>?
    @State private var tab = Tab.marks
    private enum Tab { case marks, state }
    private var edited: Bool { (saved.map { draft != $0.fields } ?? false) || exact.isUnsaved }
    private var takesMarks: Bool { ExactMarksModel.available(link) }
    private var target: [String:String] { ["kind":origin.kind,"id":origin.id] }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("阅读与标记 · " + link.label).font(.headline)
                Spacer()
                Button("关闭") { if edited { closing = true } else { dismiss() } }
                    .confirmationDialog("有改动还没有保存",isPresented:$closing) {
                        Button("放弃并关闭",role:.destructive) {
                            if let saved { draft = saved.fields }
                            exact.reset()
                            dismiss()
                        }
                        Button("继续编辑",role:.cancel) {}
                    }
            }
            if let reader, let saved {
                HStack(alignment:.top) {
                    reading(reader)
                    Divider()
                    side(saved).frame(width:300)
                }.disabled(operation != nil)
            } else if operation == nil {
                Button("重新读取") { run(.load) }
            }
            if composer.hasDraft && !composing {
                PublicationDraftNotice(composer:composer) { sharing = ""; composing = true }
            }
            if !sharing.isEmpty { Text(sharing).foregroundStyle(.secondary) }
            if !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
        }
        .padding().frame(width:940,height:640)
        .background(Theme.paper).foregroundStyle(Theme.ink)
        .tint(PaletteSelection.app.value.controlColor)
        .interactiveDismissDisabled(edited)
        .keepsUnsaved("阅读与标记里没有保存的改动",when:edited)
        // Attached here so that a check of the text neither disables nor closes an unfinished post.
        .sheet(isPresented:$composing,onDismiss:{ composer.leave() }) {
            PublicMarkSheet(composer:composer,link:link) {
                sharing = "已公开发布。"
                if let reader { shared.load(reader,on:link) }
            }
        }
        .alert("用新内容替换未发布的草稿？",isPresented:$replacing) {
            Button("保留草稿",role:.cancel) { replacement = nil }
            Button("替换",role:.destructive) {
                if let replacement { composer.annotate(replacement); composing = true }
                replacement = nil
            }
        } message: { Text(composer.discardWarning) }
        .task {
            run(.load)
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(20)) } catch { return }
                if reader != nil, operation == nil, marking == nil { await verify() }
            }
        }
        .onDisappear {
            generation = UUID()
            operation?.cancel()
            operation = nil
            marking?.cancel()
            marking = nil
            composing = false
            replacement = nil
            composer.leave()
            sharing = ""
            clear()
        }
    }

    private func reading(_ item: PersonalReader) -> some View {
        let lines = item.lines(area)
        let section: ReadingSection = area == "body" ? .body : .summary
        let blocks = Dictionary(grouping:exact.blocks[section] ?? [],by:\.paragraph)
        return VStack {
            HStack {
                ForEach(["body","summary"],id:\.self) { key in
                    Button(key == "body" ? "正文" : "小结") { area = key; index = 0; exact.selection = nil }
                        .disabled(item.lines(key).isEmpty || area == key)
                }
                Spacer()
                if takesMarks {
                    Button("划线") { mark(writes:false) }.disabled(exact.selection == nil || !canMark)
                        .publicSceneIdentifier("exact.mark",label:"划线")
                    Button("写笔记") { mark(writes:true) }.disabled(exact.selection == nil || !canMark)
                        .publicSceneIdentifier("exact.write",label:"写笔记")
                    Spacer()
                }
                Button("上一段") { index -= 1 }.disabled(index == 0)
                Text("\(index + 1) / \(lines.count)").monospacedDigit()
                Button("下一段") { index += 1 }.disabled(index + 1 >= lines.count)
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:14) {
                    ForEach(lines.indices,id:\.self) { number in
                        VStack(alignment:.leading,spacing:8) {
                            MarkedParagraph(blocks:blocks[number] ?? [],section:section,model:exact,marks:takesMarks && canMark,
                                            open:{ tab = .marks; openMark($0) },act:{ mark(writes:$0) })
                            beside(number,item)
                        }
                        .padding(.leading,8)
                        .overlay(alignment:.leading) {
                            if number == index { Rectangle().fill(Theme.accent).frame(width:2).accessibilityLabel("当前段落") }
                        }
                    }
                }.scrollTargetLayout()
            }
            .scrollPosition(id:Binding<Int?>(get:{ index },set:{ if let place = $0, lines.indices.contains(place) { index = place } }),anchor:.top)
            .id(area)
            Text("当前为\(area == "body" ? "正文" : "小结") · 第 \(index + 1) 段")
            if conflict == .progress {
                Button("采用远端位置（\(item.section == "body" ? "正文" : "小结")第 \(item.paragraph + 1) 段）") {
                    area = item.section; index = item.paragraph; conflict = nil; notice = ""
                }
            }
            Button(conflict == .progress ? "确认以当前位置覆盖" : "保存阅读进度") { run(.progress) }
                .disabled(conflict == .fields)
        }
    }

    /// The notes on whole paragraphs, and what others marked in public.
    @ViewBuilder private func beside(_ number: Int, _ item: PersonalReader) -> some View {
        ForEach(item.marks.filter { $0.section == area && $0.paragraph == number },id:\.paragraph) {
            Text($0.note.isEmpty ? "已划线" : $0.note).foregroundStyle(.secondary)
                .frame(maxWidth:.infinity,alignment:.leading)
        }
        if area == "body", PublicMarksModel.available(item,link), let marks = shared.marks {
            if let mark = item.marks.first(where:{ $0.section == "body" && $0.paragraph == number }) {
                Button(mark.note.isEmpty ? "公开这条划线…" : "公开这条批注…") { share(mark,item) }
                    .disabled(shared.busy)
                    .publicSceneIdentifier("public.marks.share" + (number == index ? "" : ".\(number)"),label:"公开这条划线或批注")
                    .frame(maxWidth:.infinity,alignment:.leading)
            }
            PublicMarksBeside(marks:marks,paragraph:number)
        }
    }

    private var canMark: Bool { operation == nil && marking == nil && exact.pending == nil }

    @ViewBuilder private func side(_ state: StateReply) -> some View {
        if takesMarks {
            VStack(alignment:.leading) {
                Picker("",selection:$tab) {
                    Text(exact.marks.isEmpty ? "划线" : "划线 \(exact.marks.count)").tag(Tab.marks)
                    Text("个人状态").tag(Tab.state)
                }.labelsHidden().pickerStyle(.segmented)
                if tab == .marks {
                    ExactMarksList(model:exact,locked:operation != nil || marking != nil,go:show) { send($0) }
                } else {
                    editor(state)
                }
            }
        } else {
            editor(state)
        }
    }

    private func show(_ mark: ExactMark) {
        guard let paragraph = mark.paragraph else { return }
        (area, index) = (mark.section.rawValue, paragraph)
    }

    /// Marks the selected words. A mark that is there already opens instead.
    private func mark(writes: Bool) {
        guard canMark, let found = exact.marking() else { return }
        tab = .marks
        exact.selection = nil
        guard let change = found.change else { return openMark(found.id) }
        send(change) { if writes { openMark(found.id) } }
    }

    /// Opening another note saves the one before it, so its words are not dropped.
    private func openMark(_ id: String) {
        guard exact.editing?.id != id else { return }
        if exact.editing?.isChanged == true {
            guard canMark, let note = exact.written() else { return }
            send(note)
        }
        exact.edit(id)
    }

    private func send(_ change: ExactMarksModel.Change, then done: @escaping () -> Void = {}) {
        guard operation == nil, marking == nil else { return }
        let token = generation
        marking = Task {
            do {
                try await exact.perform(change,through:.init(link:link,origin:origin,authorize:authorize,state:latest))
                guard generation == token, !Task.isCancelled else { return }
                // Before what follows, which may send another change.
                marking = nil
                if exact.pending == nil { done() }
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                marking = nil
                fail(error)
            }
        }
    }

    /// Reads the state again. Where only the marks moved on, the form goes on from the new version.
    private func latest() async throws -> StateReply {
        let token = generation, state = try await fields()
        if generation == token, let saved, saved.fields == state.fields { self.saved = state }
        return state
    }

    private func toggle(_ label: String, _ key: WritableKeyPath<PersonalFields,Bool?>) -> some View {
        Toggle(label,isOn:Binding(get:{ draft[keyPath:key] ?? false },set:{ draft[keyPath:key] = $0 }))
    }

    private func editor(_ state: StateReply) -> some View {
        ScrollView {
            VStack(alignment:.leading) {
                toggle("星标",\.starred)
                toggle("稍后再读",\.later)
                toggle("已读",\.read)
                TextField("备注",text:Binding(get:{ draft.remark ?? "" },set:{ draft.remark = $0 }),axis:.vertical)
                TextField("标签（每行一个）",text:Binding(
                    get:{ (draft.tags ?? []).joined(separator:"\n") },
                    set:{ draft.tags = $0.isEmpty ? [] : $0.components(separatedBy:"\n") }
                ),axis:.vertical)
                if !draft.valid { Text("备注最多 4000 字，标签最多 50 个，每个 1–64 字且不可重复。") }
                if conflict == .fields {
                    let f = state.fields
                    Text("远端 · 星标 \(f.starred == true ? "是" : "否") · 稍后再读 \(f.later == true ? "是" : "否") · 已读 \(f.read == true ? "是" : "否")")
                    Text(f.remark ?? "")
                    Text((f.tags ?? []).joined(separator:"、"))
                    Button("采用远端标记") { draft = f; conflict = nil; notice = "" }
                }
                Button(conflict == .fields ? "确认保存本地改动" : "保存个人标记") { run(.fields) }
                    .disabled(!draft.valid || draft == state.fields || conflict == .progress)
                if let reader {
                    PublicMarksPanel(model:shared,reader:reader,link:link) { area = "body"; index = $0 }
                }
            }
        }
    }

    private func share(_ mark: PersonalReader.Mark, _ item: PersonalReader) {
        sharing = ""
        let token = generation
        Task {
            guard let value = await shared.draft(mark,item,on:link), generation == token, !composing else { return }
            if composer.hasDraft {
                replacement = value
                replacing = true
            } else {
                composer.annotate(value)
                composing = true
            }
        }
    }

    private func authorize() async throws {
        try Task.checkCancellation()
        let a: PersonalAccess = try await link.api.call("capabilities")
        try Task.checkCancellation()
        guard a.accepts(link.info) else { throw Invalid.response }
    }

    private func read() async throws -> PersonalReader {
        let item: PersonalReader = try await link.api.call("reader",target)
        guard item.matches(origin) else { throw Invalid.response }
        return item
    }

    private func fields() async throws -> StateReply {
        let value: StateReply = try await link.api.call("personal_get",["target":target])
        guard value.version >= 0, value.version < Int.max else { throw Invalid.response }
        return value
    }

    /// Hides what came from the service. Text the user typed is their own and stays until the app quits.
    @discardableResult private func clear() -> Bool {
        let text = [saved.map { Self.unsaved(draft,since:$0.fields) } ?? "",exact.unsavedText]
            .filter { !$0.isEmpty }.joined(separator:"\n")
        ReviewUnsaved.shared.keep(text,session:nil,account:ReviewUnsaved.account(link))
        shared.reset()
        marking?.cancel()
        marking = nil
        exact.reset()
        reader = nil; saved = nil; draft = PersonalFields(); conflict = nil
        area = "body"; index = 0; notice = ""
        return !text.isEmpty
    }

    static func unsaved(_ draft: PersonalFields, since saved: PersonalFields) -> String {
        var parts = [String]()
        if draft.remark != saved.remark, let remark = draft.remark, SparkText.hasVisibleText(remark) { parts.append(remark) }
        if draft.tags != saved.tags, let tags = draft.tags?.filter(SparkText.hasVisibleText), !tags.isEmpty {
            parts.append("标签：" + tags.joined(separator:"、"))
        }
        return parts.joined(separator:"\n")
    }

    /// Checks in the background that the account may still see this. Typing and saving go on meanwhile.
    private func verify() async {
        let token = generation
        do {
            try await authorize()
            _ = try await read()
            // Marks that the phone made meanwhile appear while the page stays open.
            guard takesMarks, operation == nil, marking == nil else { return }
            let state = try await latest()
            if generation == token, marking == nil { await exact.take(state) }
        } catch {
            guard !Task.isCancelled, generation == token else { return }
            fail(error,verifying:true)
        }
    }

    /// Without an answer nothing is known about access, so the page and the text stay for another try.
    private func fail(_ error: Error, verifying: Bool = false) {
        guard ReviewFailure(error) != .retry else {
            if !verifying { notice = saved == nil ? "暂时连不上服务，请稍后重新读取。" : "暂时连不上服务。内容还在，请稍后重试。" }
            return
        }
        operation?.cancel()
        let kept = clear()
        notice = "无法核验账号、权限或资料版本，已清空页面。请重新打开资料。" + (kept ? "没有保存的文字已保留，可以在复盘页找回。" : "")
    }

    private func run(_ action: Action) {
        guard operation == nil else { return }
        let token = generation
        operation = Task {
            defer { if generation == token { operation = nil } }
            do {
                try await authorize()
                if action == .load {
                    let state = try await fields()
                    let item = try await read()
                    try await authorize()
                    exact.open(item)
                    if takesMarks { await exact.take(state) }
                    try Task.checkCancellation()
                    reader = item; saved = state; draft = state.fields
                    area = item.section; index = item.paragraph; notice = ""
                    shared.load(item,on:link)
                    return
                }
                guard let old = reader, let base = saved else { throw Invalid.response }
                do {
                    if action == .progress {
                        // Never replay reading_save. A lost reply falls through to reader reconciliation.
                        let receipt: Receipt = try await link.api.call("reading_save",old.payload(area,index))
                        guard receipt.version == old.version + 1 else { throw Invalid.response }
                    } else {
                        let request = UUID().uuidString
                        let receipt: Receipt = try await ReviewDelivery.send {
                            try await authorize()
                            return try await link.api.call("personal_patch",[
                                "target":target,"sourceRev":origin.rev,"baseVersion":base.version,
                                "request":request,"set":draft.changes(from:base.fields),"remove":[String]()
                            ])
                        }
                        guard receipt.version == base.version + 1 else { throw Invalid.response }
                    }
                } catch let error as ServiceConnection.Failure where error.code == 409 {
                    // Compare the latest authorized snapshot before offering an explicit retry.
                } catch is URLError {
                    try Task.checkCancellation()
                }
                let item = try await read()
                let state = action == .fields ? try await fields() : base
                try await authorize()
                if action == .progress {
                    reader = item
                    conflict = item.confirms(old,area,index) ? nil : .progress
                } else {
                    draft = draft.rebased(from:base.fields,onto:state.fields)
                    saved = state
                    if takesMarks { await exact.take(state) }
                    conflict = draft == state.fields ? nil : .fields
                }
                notice = conflict == nil ? "已与远端核对一致" : "保存未确认或远端有更新，请核对后选择。"
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                fail(error)
            }
        }
    }
}
