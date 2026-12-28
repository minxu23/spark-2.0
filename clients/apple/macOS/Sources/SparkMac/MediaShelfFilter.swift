import SwiftUI

/// The closed control stays compact even when a series has a long name.
struct MediaShelfFilter: View {
    enum Field {
        case year, topic, series
        var title: String {
            switch self { case .year: "全部年份"; case .topic: "全部主题"; case .series: "全部系列" }
        }
        var width: CGFloat {
            switch self { case .year: 100; case .topic: 120; case .series: 156 }
        }
        var popupWidth: CGFloat {
            switch self { case .year: 164; case .topic: 220; case .series: 314 }
        }
    }

    let field: Field
    let values: [String]
    let selection: String
    var aliases: [String: String] = [:]
    let choose: (String) -> Void
    @State private var expanded = false
    @State private var hovered = false
    @Environment(ReaderPreferences.self) private var prefs

    var body: some View {
        let active = !selection.isEmpty
        let label = active ? selection : field.title
        let short = field == .series && active ? aliases[label] ?? MeetingCoverName.abbreviation(label) : nil
        let accent = prefs.accent
        let shape = RoundedRectangle(cornerRadius: 9)
        Button { expanded.toggle() } label: {
            HStack(spacing: 6) {
                Text(short ?? label).font(.system(size: 13, weight: active ? .semibold : .medium))
                    .lineLimit(1).foregroundStyle(active || expanded ? accent : Theme.ink)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                    .foregroundStyle(active || expanded ? accent : Theme.muted)
            }
            .padding(.horizontal, 12).frame(width: field.width, height: 33)
            .background(Theme.soft, in: shape)
            .overlay {
                shape.fill(accent.opacity(active || expanded ? 0.08 : 0))
                    .strokeBorder(active || expanded ? accent.opacity(0.36) : hovered ? Theme.muted.opacity(0.58) : Theme.rule)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .help(label).accessibilityLabel(field.title).accessibilityValue(label)
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            MediaFilterList(field: field, values: values, selection: selection, aliases: aliases) { value in
                expanded = false
                if selection != value { choose(value) }
            }
        }
    }
}

struct MediaFilterList: View {
    let field: MediaShelfFilter.Field
    let values: [String]
    let selection: String
    let aliases: [String: String]
    let choose: (String) -> Void
    @Environment(ReaderPreferences.self) private var prefs
    @State private var query = ""
    @State private var hovered: String?
    @FocusState private var focused: String?
    @FocusState private var editing: Bool

    static func matches(_ value: String, query: String, aliases: [String: String]) -> Bool {
        if value.localizedStandardContains(query) { return true }
        return aliases[value]?.localizedStandardContains(query) == true ||
            MeetingCoverName.abbreviation(value)?.localizedStandardContains(query) == true
    }

    var body: some View {
        let search = values.count > 8
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = term.isEmpty ? [""] + values : values.filter {
            field == .series ? Self.matches($0, query: term, aliases: aliases) : $0.localizedStandardContains(term)
        }
        VStack(spacing: 0) {
            if search {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                    TextField(field == .series ? "搜索系列或简称" : "搜索选项", text: $query)
                        .textFieldStyle(.plain).focused($editing)
                        .onSubmit { if let first = rows.first { choose(first) } }
                        .onKeyPress(.downArrow) { focused = rows.first; return .handled }
                }.padding(.horizontal, 11).frame(height: 34)
                    .background(Theme.sidebar, in: .rect(cornerRadius: 8)).padding(.bottom, 6)
            }
            if rows.isEmpty {
                Text("没有匹配的选项").foregroundStyle(Theme.muted).frame(height: 64)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows, id: \.self) { value in
                                row(value).id(value)
                                if value.isEmpty && rows.count > 1 {
                                    Divider().padding(.horizontal, 9).padding(.vertical, 4)
                                }
                            }
                        }
                    }
                    .frame(height: min(306, CGFloat(rows.count) * 33 + (term.isEmpty && rows.count > 1 ? 9 : 0)))
                    .onAppear { proxy.scrollTo(selection, anchor: .center) }
                    .onChange(of: query) { proxy.scrollTo(rows.first ?? "", anchor: .top) }
                    .onChange(of: focused) { if let focused { hovered = nil; proxy.scrollTo(focused) } }
                }
            }
        }
        .padding(7).frame(width: field.popupWidth).font(.system(size: 13))
        .onAppear { if search { editing = true } else { focused = selection } }
        .onMoveCommand { direction in
            guard !rows.isEmpty, direction == .up || direction == .down else { return }
            let i = rows.firstIndex(of: focused ?? selection) ?? 0
            if i == 0 && direction == .up && search { editing = true }
            else { focused = rows[(i + (direction == .up ? -1 : 1) + rows.count) % rows.count] }
        }
    }

    private func row(_ value: String) -> some View {
        let current = selection == value
        let highlighted = (hovered ?? focused) == value
        let label = value.isEmpty ? field.title : value
        let short = field == .series && !value.isEmpty ? aliases[value] ?? MeetingCoverName.abbreviation(value) : nil
        return Button { choose(value) } label: {
            HStack(spacing: 8) {
                if let short, !value.hasPrefix(short) {
                    Text(short).fontWeight(.semibold).lineLimit(1).layoutPriority(1)
                    Text(label).font(.callout).foregroundStyle(Theme.muted).lineLimit(1)
                } else {
                    Text(label).lineLimit(1).fontWeight(current ? .semibold : .regular)
                }
                Spacer(minLength: 2)
                if current { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)) }
            }
            .foregroundStyle(current ? prefs.accent : Theme.ink)
            .padding(.horizontal, 10).frame(height: 33)
            .background(highlighted ? prefs.accent.opacity(0.10) : Color.clear, in: .rect(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusEffectDisabled().focused($focused, equals: value)
        .onHover { inside in
            if inside { hovered = value } else if hovered == value { hovered = nil }
        }
        .help(label).accessibilityAddTraits(current ? .isSelected : [])
    }
}
