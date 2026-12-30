import SparkCore
import SparkMobile
import SwiftUI

/// Filter rows only. SparkShell owns the panel frame and the switch to the library navigation.
struct CatalogPanel: View {
    let connection: Connection
    @Environment(CatalogState.self) private var catalog
    @Environment(Place.self) private var place
    @Environment(SparkChrome.self) private var chrome
    @Environment(MobileSession.self) private var session
    @Environment(\.sparkForm) private var form
    @Environment(\.locale) private var locale

    var body: some View {
        if let kind = CatalogKind(rawValue: place.base?.category ?? "") {
            let directory = catalog.directory(connection, kind)
            let metadata = CatalogFeedMetadata(feeds: connection.isLocal ? session.subscriptions?.feeds ?? [] : [], kind: kind)
            let options = catalog.options(kind.rawValue)
            let base = place.base ?? ShelfFilter(category: kind.rawValue)
            let articles = connection.list(base)
            let snapshot = options.groups ? directory.snapshot : directory.snapshot.documents(articles, connection: connection, options: options, kind: kind)
            var unscoped: CatalogState.Options {
                var copy = options
                copy.scope = .all
                return copy
            }
            let groups = snapshot.filtered(unscoped, metadata: metadata, pins: catalog.pins, kind: kind)
            if kind == .meeting, let source = catalog.source, source.kind == .meeting {
                editions(in: directory.snapshot, current: source)
            } else if kind == .meeting {
                var anyYear: CatalogState.Options {
                    var copy = options
                    copy.year = nil
                    return copy
                }
                let all = snapshot.filtered(anyYear, metadata: metadata, pins: catalog.pins, kind: kind)
                let years = Dictionary(grouping: all.filter { Int($0.source.year) != nil }) { $0.source.year }
                row(words("全部年份", "All years"), count: amount(all, mode: options.groups), active: options.year == nil, unit: kind, groups: options.groups) {
                    catalog.update(kind.rawValue) { $0.year = nil }
                }
                ForEach(years.keys.sorted(by: >), id: \.self) { year in
                    row(words("\(year) 年", year), count: amount(years[year] ?? [], mode: options.groups), active: options.year == Int(year), unit: kind, groups: options.groups) {
                        catalog.update(kind.rawValue) { $0.year = Int(year) }
                    }
                    .accessibilityIdentifier("catalog.panel.year." + year)
                }
            } else {
                categories(snapshot, metadata: metadata, kind: kind, options: options, groups: groups)
            }
        }
    }

    @ViewBuilder private func editions(in snapshot: CatalogSnapshot, current: CatalogSource) -> some View {
        section(current.name)
        ForEach(snapshot.groups.filter { $0.source.name == current.name }.sorted { $0.source.year > $1.source.year }) { edition in
            let year = edition.source.year
            let title = year.isEmpty ? words("年份未知", "Unknown year") : words("\(year) 年", year)
            row(title, count: edition.items.count, active: current == edition.source, unit: .meeting) {
                place.shelf = nil
                catalog.source = edition.source
            }
            .accessibilityIdentifier("catalog.edition." + year)
        }
    }

    @ViewBuilder private func categories(_ snapshot: CatalogSnapshot, metadata: CatalogFeedMetadata, kind: CatalogKind,
                                        options: CatalogState.Options, groups: [CatalogGroup]) -> some View {
        var unscoped: CatalogState.Options {
            var value = options
            if value.scope == .pinned { value.scope = .all }
            value.topic = nil
            return value
        }
        let available = snapshot.filtered(unscoped, metadata: metadata, pins: catalog.pins, kind: kind)
        let topics = Dictionary(grouping: available) { metadata.group($0.source) ?? "" }
        let named = topics.keys.filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let pinned = available.filter { catalog.pins.contains($0.source) }
        row(words("全部分类", "All categories"), count: amount(available, mode: options.groups),
            active: options.topic == nil && options.scope != .pinned, unit: kind, groups: options.groups) {
            catalog.update(kind.rawValue) {
                $0.topic = nil
                if $0.scope == .pinned { $0.scope = .all }
            }
        }
        row(CatalogScope.pinned.title(locale), count: amount(pinned, mode: options.groups), active: options.scope == .pinned, unit: kind, groups: options.groups) {
            catalog.update(kind.rawValue) { $0.topic = nil; $0.scope = .pinned }
        }
        .accessibilityIdentifier("catalog.panel.pinned")
        ForEach(named, id: \.self) { topic in
            row(topic, count: amount(topics[topic] ?? [], mode: options.groups), active: options.topic == topic, unit: kind, groups: options.groups) {
                catalog.update(kind.rawValue) {
                    $0.topic = topic
                    if $0.scope == .pinned { $0.scope = .all }
                }
            }
        }
        if !pinned.isEmpty {
            Rule().padding(.vertical, 10)
            section(kind == .podcast ? words("固定节目", "Pinned shows") : words("固定订阅源", "Pinned sources"))
            ForEach(pinned) { group in
                row(group.source.name, count: group.items.count, active: catalog.source == group.source, unit: kind) {
                    catalog.source = group.source
                }
            }
        }
        if kind == .information && connection.isLocal {
            ForEach([CatalogScope.subscribed, .unsubscribed], id: \.self) { scope in
                let count = amount(groups.filter { (metadata.feed($0.source) != nil) == (scope == .subscribed) }, mode: options.groups)
                row(scope.title(locale), count: count, active: options.scope == scope, unit: kind, groups: options.groups) {
                    catalog.update(kind.rawValue) { $0.scope = scope }
                }
            }
        }
    }

    private func amount(_ groups: [CatalogGroup], mode: Bool) -> Int {
        mode ? groups.count : groups.reduce(0) { $0 + $1.items.count }
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.headline.weight(.semibold))
            .foregroundStyle(Color.tone(.ink))
            .frame(minHeight: 44)
            .padding(.horizontal, 8)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ title: String, count: Int?, active: Bool, unit: CatalogKind? = nil,
                     groups: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            action()
            if form != .pad { chrome.closePanel() }
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: title).font(.subheadline.weight(active ? .semibold : .regular))
                    .foregroundStyle(Color.tone(active ? .accent : .ink))
                Spacer(minLength: 0)
                if let count {
                    let value = unit?.count(count, locale: locale, groups: groups) ?? count.formatted()
                    Text(verbatim: value).font(.footnote).foregroundStyle(Color.tone(active ? .accent : .muted))
                }
                Image(systemName: "checkmark").font(.caption).foregroundStyle(Color.tone(.accent))
                    .opacity(active ? 1 : 0).accessibilityHidden(true)
            }
            .frame(minHeight: 46)
            .padding(.horizontal, 8)
            .background(active ? Color.tone(.signal).opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func words(_ zh: String, _ en: String) -> String { catalogWords(locale, zh, en) }
}
