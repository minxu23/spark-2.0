import SwiftUI
import UniformTypeIdentifiers

struct ReadingPanel: View {
    @Environment(ReaderPreferences.self) private var prefs
    @State private var fonts = false
    @State private var importing = false
    @State private var imported: String?
    @State private var message = ""
    let textWidth: CGFloat
    let relatedHint: String
    let brief: Bool
    let podcast: Bool
    let done: () -> Void

    var body: some View {
        @Bindable var settings = prefs
        let size = Binding(get: { prefs.readingLayout(podcast: podcast).size }, set: { prefs.setSize($0) })
        let width = Binding(get: { prefs.readingLayout(podcast: podcast).width }, set: { prefs.setWidth($0) })
        VStack(spacing: 0) {
            Group {
                if fonts {
                    Text("更多字体")
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .leading) {
                            Button("返回", systemImage: "chevron.left") { fonts = false }
                                .accessibilityIdentifier("reading.fonts.back")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(prefs.accent)
                                .keyboardShortcut(.cancelAction)
                        }
                } else {
                    HStack {
                        Text("阅读版式")
                        Spacer()
                        Button("完成", action: done)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(prefs.accent)
                    }
                }
            }
            .font(.system(size: 16, weight: .semibold))
            .buttonStyle(.plain).padding(.horizontal, 18).frame(height: 48)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    if fonts {
                        fontLibrary
                    } else {
                        fontPicker("标题字体", Binding(get: { brief ? prefs.briefHeading : prefs.readingLayout(podcast: podcast).heading },
                            set: { prefs.setHeading($0) }))
                        segments("标题大小", $settings.layout.scale, [("小", 0.85), ("标准", 1), ("大", 1.2)])
                        segments("标题颜色", $settings.layout.tinted, [("同正文", false), ("主题色", true)])
                        Rectangle().fill(Theme.rule).frame(height: 1).padding(.vertical, 3)
                        fontPicker("正文字体", Binding(get: { prefs.readingLayout(podcast: podcast).body },
                            set: { prefs.setBody($0) }))
                        range("正文字号", size, ReaderPreferences.Layout.sizeRange, step: 1)
                        segments("正文对齐", $settings.layout.justified, [("左对齐", false), ("两端对齐", true)])
                        Button("更多字体与下载", systemImage: "plus") { fonts = true }
                            .accessibilityIdentifier("reading.fonts.open")
                            .buttonStyle(.plain).foregroundStyle(prefs.accent).frame(height: 21.7)
                        Rectangle().fill(Theme.rule).frame(height: 1).padding(.vertical, 3)
                        segments("行距", $settings.layout.line, [("紧凑", 1.55), ("标准", 1.88), ("宽松", 2.15)])
                        range("自定义行距", $settings.layout.line, ReaderPreferences.Layout.lineRange, step: 0.01)
                        segments("段间距", $settings.layout.gap, [("小", 0.55), ("标准", 1), ("大", 1.55)])
                        segments("正文宽度", width, [("窄", 540), ("标准", podcast ? ReaderPreferences.Layout.podcastWidth : ReaderPreferences.Layout().width), ("宽", 820)])
                        range("自定义宽度", width, ReaderPreferences.Layout.widthRange, step: 2)
                        Rectangle().fill(Theme.rule).frame(height: 1).padding(.vertical, 3)
                        papers
                        segments("阅读布局", $settings.layout.split, [("单栏", false), ("分栏", true)])
                        segments("相关阅读", $settings.layout.related, [("关闭", false), ("显示", true)])
                        Text("正文宽 \(Int(textWidth)) 点" + (textWidth + 1 < width.wrappedValue ? " · 已适应窗口" : "") + (relatedHint.isEmpty || brief ? "" : " · " + relatedHint))
                            .padding(.top, 2).font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 10)
            }.scrollIndicators(.never)
            if !fonts {
                Divider()
                HStack {
                    Button("恢复默认") { prefs.reset() }.buttonStyle(.plain)
                    Spacer()
                    Text(prefs.usesTemporaryFont ? "导入字体仅本次运行有效" : ReaderPreferences.preview ? "试读模式" : "自动保存")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }.padding(.horizontal, 18).frame(height: 42)
            }
        }
        .background(Theme.sidebar)
        .fileImporter(isPresented: $importing, allowedContentTypes: ReaderPreferences.fontExtensions.compactMap { UTType(filenameExtension: $0) }) { result in
            do {
                imported = try prefs.addFont(result.get())
                message = prefs.faces.first(where: { $0.id == imported })?.label ?? ""
            } catch {
                let failure = error as NSError
                if failure.domain == NSCocoaErrorDomain && failure.code == CocoaError.userCancelled.rawValue { return }
                imported = nil
                message = "导入失败。请检查字体格式和大小，或改用系统可解析的 TTF、OTF 文件。"
            }
        }
    }

    private func fontPicker(_ name: String, _ choice: Binding<String>) -> some View {
        HStack {
            Text(name)
            Spacer()
            Menu {
                ForEach(prefs.faces, id: \.id) { face in
                    Button {
                        choice.wrappedValue = face.id
                    } label: {
                        if choice.wrappedValue == face.id { Label(face.label, systemImage: "checkmark") }
                        else { Text(face.label) }
                    }
                }
            } label: {
                HStack {
                    Text(label(choice)).font(.system(size: 14)).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.down").font(.caption)
                }
                .padding(.leading, 13).padding(.trailing, 6).frame(width: 202, height: 32)
                .background(Theme.paper, in: .rect(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(Theme.rule) }
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel(name).accessibilityValue(label(choice))
        }
    }

    private func label(_ choice: Binding<String>) -> String {
        prefs.faces.first { $0.id == choice.wrappedValue }?.label ?? "系统字体"
    }

    private func segments<T: Hashable>(_ name: String, _ choice: Binding<T>, _ items: [(String, T)]) -> some View {
        HStack {
            Text(name)
            Spacer()
            HStack(spacing: 0) {
                ForEach(items, id: \.0) { item in
                    let selected = choice.wrappedValue == item.1
                    Button {
                        choice.wrappedValue = item.1
                    } label: {
                        Text(item.0).font(.system(size: 12, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? prefs.accent : Theme.ink)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(selected ? Theme.soft : .clear, in: .rect(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name + "，" + item.0)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(3).frame(width: 202, height: 32.6)
            .background(Theme.paper, in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).stroke(Theme.rule) }
        }
    }

    private func range(_ name: String, _ value: Binding<Double>, _ bounds: ClosedRange<Double>, step: Double) -> some View {
        ReadingRange(name: name, value: value, bounds: bounds, step: step)
    }

    private var papers: some View {
        HStack(spacing: 0) {
            ForEach(["跟随", "云舞白", "纯白", "暖纸", "深色"], id: \.self) { name in
                let selected = prefs.layout.sheet == name
                Button {
                    prefs.layout.sheet = name
                } label: {
                    VStack(spacing: 3) {
                        Circle().fill(ReaderPreferences.Layout(sheet: name).background)
                            .overlay { if name == "跟随" { HStack(spacing: 0) { Theme.soft; Theme.ink }.clipShape(Circle()).rotationEffect(.degrees(20)) } }
                            .overlay { Circle().stroke(Theme.muted.opacity(0.35)) }
                            .frame(width: 25, height: 25)
                            .padding(3)
                            .overlay { if selected { Circle().stroke(prefs.signal, lineWidth: 2) } }
                        Text(name).font(.system(size: 12)).foregroundStyle(selected ? prefs.accent : Theme.ink)
                    }.frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.padding(.top, 1).padding(.bottom, 7)
    }

    @ViewBuilder private var fontLibrary: some View {
        Text("从文件试用").font(.headline)
        Text("支持 TTF、OTF、WOFF、WOFF2，文件和声明的解压大小均限 32 MiB。字体仅在本次运行中使用。").foregroundStyle(Theme.muted)
        Button { importing = true } label: {
            Text("选择字体文件…")
                .frame(maxWidth: .infinity, minHeight: 35)
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.rule))
        }.buttonStyle(.plain)
        if !message.isEmpty { Text(message) }
        if let imported {
            HStack {
                Button("用作标题") { prefs.setHeading(imported); fonts = false }
                Button("用作正文") { prefs.setBody(imported); fonts = false }
            }
        }
        Divider()
        Text("开源字体").font(.headline)
        Text("在发布页下载并解压，再选择字体文件。").foregroundStyle(Theme.muted)
        ForEach(Self.downloads, id: \.repo) { font in
            VStack(alignment: .leading, spacing: 5) {
                if let url = URL(string: "https://github.com/\(font.repo)/releases") {
                    Link(destination: url) { Text(font.title + " ↗").fontWeight(.semibold) }
                        .foregroundStyle(prefs.accent)
                        .disabled(!ReaderPreferences.allowsBrowser)
                }
                Text(font.description).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }.padding(.vertical, 5)
        }
        Divider()
        Text("系统字体").font(.headline)
        Text("可用字体会出现在标题和正文菜单里。").foregroundStyle(Theme.muted)
        Text(prefs.faces.filter { $0.id != "system" && prefs.trialFonts[$0.id] == nil }
            .map(\.label).joined(separator: "、"))
            .font(.system(size: 12)).foregroundStyle(Theme.muted)
    }

    private static let downloads: [(title: String, repo: String, description: String)] = [
        ("霞鹜文楷屏幕阅读版", "lxgw/LxgwWenKai-Screen", "笔画稍厚，适合小字号"),
        ("思源宋体", "adobe-fonts/source-han-serif", "字重丰富，适合篇名与长文"),
        ("朱雀仿宋", "TrionesType/zhuque", "字形修长，适合散文与随笔"),
        ("霞鹜文楷", "lxgw/LxgwWenKai", "已内置试排字体，发布页提供完整字体"),
        ("思源黑体", "adobe-fonts/source-han-sans", "已内置试排字体，发布页提供完整字体")
    ]
}

private struct ReadingRange: View {
    let name: String
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let step: Double
    @Environment(ReaderPreferences.self) private var prefs
    @FocusState private var editing: Bool
    @State private var draft = ""
    @State private var hovering = false
    @GestureState private var dragging = false
    @FocusState private var sliderFocused: Bool

    private var formatted: String { String(format: step < 1 ? "%.2f" : "%.0f", value) }

    private func apply(_ number: Double) {
        guard number.isFinite else { return }
        let clipped = min(bounds.upperBound, max(bounds.lowerBound, number))
        value = ((clipped / step).rounded() * step * 100).rounded() / 100
    }

    private var track: some View {
        let span = bounds.upperBound - bounds.lowerBound
        let fraction = min(1, max(0, (value - bounds.lowerBound) / span))
        return GeometryReader { geo in
            let travel = max(1, geo.size.width - 18)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.ink.opacity(0.18)).frame(height: 4)
                Capsule().fill(prefs.signal).frame(width: 9 + travel * fraction, height: 4)
                Circle().fill(Color.white).frame(width: 18, height: 18)
                    .overlay { Circle().stroke(.black.opacity(0.12)) }
                    .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
                    .background { Circle().fill(prefs.signal.opacity(dragging ? 0.28 : hovering ? 0.14 : 0)).padding(-4) }
                    .offset(x: travel * fraction)
            }
            .frame(height: geo.size.height).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { point in
                    editing = false
                    apply(bounds.lowerBound + span * (point.location.x - 9) / travel)
                })
        }
        .frame(width: 140, height: 28)
        .onHover { hovering = $0 }
        .focusable().focused($sliderFocused).focusEffectDisabled()
        .overlay { if sliderFocused { RoundedRectangle(cornerRadius: 6).stroke(prefs.signal, lineWidth: 2) } }
        .onKeyPress(.leftArrow) { apply(value - step); return .handled }
        .onKeyPress(.rightArrow) { apply(value + step); return .handled }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: apply), in: bounds, step: step) { Text(name) }
                .accessibilityValue(formatted)
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(name)
            Spacer(minLength: 0)
            track
            HStack(spacing: 3) {
                TextField(name, text: $draft)
                    .textFieldStyle(.plain).focused($editing).multilineTextAlignment(.trailing)
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .accessibilityLabel(name + "数值")
                    .onSubmit { editing = false }
                    .onExitCommand { draft = formatted; editing = false }
                    .onChange(of: editing) { _, focused in
                        if !focused {
                            if let n = Double(draft.replacingOccurrences(of: ",", with: ".")) { apply(n) }
                            draft = formatted
                        }
                    }
                    .onChange(of: value, initial: true) { _, _ in
                        if !editing { draft = formatted }
                    }
                Text(step < 1 ? "倍" : "点").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 5).frame(width: 54, height: 27)
            .background(Theme.paper, in: .rect(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(editing ? prefs.signal : .clear, lineWidth: 2) }
        }
    }
}
