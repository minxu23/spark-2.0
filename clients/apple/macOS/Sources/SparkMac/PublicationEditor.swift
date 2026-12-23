import SparkCore
import SwiftUI

/// Editing, full preview and confirmation of one post. Shared by the square and the reader.
struct PublicationEditor: View {
    @Bindable var composer: PublicationComposer
    let link: ServiceLink
    let busy: Bool
    var recommend: (() -> Void)? = nil
    let publish: () -> Void

    private var recommends: Bool { link.info.canUsePublicSources }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let preview = composer.preview {
                Text("发布预览").font(.headline).accessibilityAddTraits(.isHeader)
                Text(verbatim: recommends ? "受众 · 这台 Cloud 的所有成员" : "受众 · " + link.name + " 的公共服务读者")
                Text(verbatim: "发布至 · " + link.label).foregroundStyle(Theme.muted)
                Text(verbatim: preview.kind.title + " · 公开昵称 " + preview.nickname)
                if preview.anchor != nil { Text("位置 · 广场，以及同一篇文章的这一段旁边") }
                if recommends || composer.isMark {
                    Text(preview.pictures.isEmpty ? "不含图片和附件" : "含下面 \(preview.pictures.count) 张图片，不含其他附件")
                        .foregroundStyle(Theme.muted)
                }
                if !preview.url.isEmpty { Text(verbatim: "原文 · " + preview.url).textSelection(.enabled) }
                Text(verbatim: preview.title).font(.headline)
                PublicPostBody(text: preview.text, pictures: composer.chosen.compactMap { index in
                    if case .ready(let picture) = composer.pictureStates[index] { picture } else { nil }
                }, label: "将公开的图片")
                Text("已确认拥有公开这些内容的权利。").font(.callout).foregroundStyle(Theme.muted)
                Button(composer.attempted ? "再次确认公开发布" : "确认公开发布") { publish() }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || !link.info.canPublish)
                    .publicSceneIdentifier("public.history.confirmPublish", label: "确认公开发布")
                if !composer.attempted {
                    Button("返回编辑") { composer.edit() }
                }
            } else {
                Text(composer.isMark ? "公开这条划线或批注" : (composer.copy == nil ? "手工发布一条内容" : "推荐剪藏到广场"))
                    .font(.headline).accessibilityAddTraits(.isHeader)
                if let copy = composer.copy {
                    Text("已去掉 \(copy.notes) 处私人批注或划线标记，\(composer.placed ? "「［图片 1］」这样的标记是图片的位置，公开后显示为图片。" : "正文里的 \(copy.images) 处图片引用也已去掉。")请通读正文，确认没有其他私人内容。")
                        .accessibilityIdentifier("public.recommend.removed")
                    if let heic = copy.heic, heic > 0 {
                        Text("附件里有 \(heic) 张 HEIC 照片不能公开。请重新分享这篇文章，发送时会转成 JPEG。需要勾选「替换以前发过的图片和附件」才能换掉原来的 HEIC。")
                            .font(.callout).foregroundStyle(Theme.muted)
                            .publicSceneIdentifier("public.recommend.heic", label: "附件里有 HEIC 照片不能公开")
                    }
                    if copy.localPaths {
                        Label("正文里有像本机文件路径的文字，请检查后再公开。", systemImage: "exclamationmark.triangle")
                    }
                    if let recommend { Button("重新选择文稿") { recommend() }.disabled(busy) }
                } else if composer.isMark {
                    Text(composer.draft.anchor == nil ? "这条内容只显示在广场。"
                         : "除了广场，其他成员读到同一篇文章时，这条内容也会显示在这一段旁边。")
                        .foregroundStyle(Theme.muted)
                } else {
                    Picker("类型", selection: $composer.draft.kind) {
                        ForEach(PublicationDraft.Kind.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                }
                TextField("标题", text: $composer.draft.title).textFieldStyle(.roundedBorder)
                TextField("公开昵称", text: $composer.draft.nickname).textFieldStyle(.roundedBorder)
                if recommends || composer.isMark {
                    TextField("原文链接（可不填）", text: $composer.draft.url).textFieldStyle(.roundedBorder)
                    if composer.draft.invalidURL {
                        Text("原文链接需以 https:// 开头，且不含空格和 # 号，也可以留空。")
                            .font(.callout).foregroundStyle(Theme.muted)
                    }
                }
                Text("正文").font(.callout)
                TextEditor(text: $composer.draft.text)
                    .frame(minHeight: composer.copy == nil ? 100 : 220)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(Theme.sidebar, in: .rect(cornerRadius: 6))
                    .accessibilityLabel("正文")
                if !composer.offered.isEmpty { pictures }
                Toggle("我拥有公开发布这段内容的权利", isOn: $composer.draft.confirmsRights)
                    .publicSceneIdentifier("public.history.rights", label: "我拥有公开发布这段内容的权利")
                if composer.draft.confirmsRights && composer.draft.invalidFields {
                    Text("请填写三项内容。标题最多 256 字，公开昵称最多 64 字，剪藏正文最多 30 万字，批注最多 5 万字。标题和昵称需为单行。")
                        .font(.callout).foregroundStyle(Theme.muted)
                }
                Button("预览内容与受众") {
                    composer.showPreview()
                }
                    .disabled(composer.isLoadingPictures || !composer.draft.canPreview || !link.info.canPublish)
                    .publicSceneIdentifier("public.history.preview", label: "预览内容与受众")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var pictures: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("随正文公开的图片（不想公开的取消勾选，最多 \(composer.pictureLimit) 张）").font(.headline)
            Text("拍摄地点、设备等附带信息会去掉。画面里的人脸、文字和地点不会处理，请看一遍。")
                .font(.callout).foregroundStyle(Theme.muted)
            ForEach(composer.offered.indices, id: \.self) { index in
                let name = (composer.placed ? "图片 \(index + 1) · " : "") + composer.offered[index].name
                    + (composer.loose.contains(index) ? "（正文没有引用）" : "")
                Toggle(isOn: Binding(get: { composer.picked.contains(index) }, set: { composer.pick(index, $0) })) {
                    Text(verbatim: name)
                }
                .disabled(!composer.canPick(index))
                .publicSceneIdentifier("public.recommend.picture.\(index)", label: name)
                switch composer.pictureStates[index] {
                case .ready(let picture): PublicPictureView(picture: picture, label: "处理后的图片 " + name)
                case .refused: Text("无法处理，不能公开。").font(.callout).foregroundStyle(Theme.muted)
                case .failed:
                    HStack {
                        Text("读取失败，暂时不能勾选。").font(.callout).foregroundStyle(Theme.muted)
                        Button("重试") { composer.loadPictures(on: link) }.disabled(composer.isLoadingPictures)
                    }
                default: Text("正在处理…").font(.callout).foregroundStyle(Theme.muted)
                }
            }
            if composer.picked.count == composer.pictureLimit, composer.offered.count > composer.pictureLimit {
                Text("已选满 \(composer.pictureLimit) 张。").font(.callout).foregroundStyle(Theme.muted)
            }
        }
    }
}

extension PublicationComposer {
    var discardWarning: String {
        attempted ? "上次发布可能已经成功。请先在公共订阅的发布记录「本人历史」里核对。" : "草稿只保存在这次连接里，放弃后不能恢复。"
    }
}

/// Offers the unpublished draft of this connection again.
struct PublicationDraftNotice: View {
    let composer: PublicationComposer
    let resume: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "有一条未发布的草稿：" + (SparkText.hasVisibleText(composer.draft.title) ? composer.draft.title : "未填标题"))
            if composer.attempted {
                Text("上次发布的结果没有确认。继续时会用原内容核对，不会重复发布。").foregroundStyle(Theme.muted)
            }
            HStack {
                Button("继续编辑") { resume() }.publicSceneIdentifier("public.draft.resume", label: "继续编辑草稿")
                PublicationDiscardButton(composer: composer)
            }
        }
        .font(.callout)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.sidebar, in: .rect(cornerRadius: 8))
    }
}

struct PublicationDiscardButton: View {
    let composer: PublicationComposer
    var discarded: () -> Void = {}
    @State private var asking = false

    var body: some View {
        Button("放弃草稿…") { asking = true }
            .disabled(composer.publishing)
            .publicSceneIdentifier("public.draft.discard", label: "放弃草稿")
            .alert("放弃这条草稿？", isPresented: $asking) {
                Button("保留", role: .cancel) {}
                Button("放弃", role: .destructive) { composer.close(); discarded() }
            } message: { Text(composer.discardWarning) }
    }
}
