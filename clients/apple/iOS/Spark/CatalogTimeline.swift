import SparkCore
import SparkMobile
import SwiftUI

/// One shelf owns one timeline. Geometry, not the number of fetched pages,
/// determines the month. Keep only keys and dates outside the live list.
@MainActor @Observable final class CatalogTimeline {
    struct Entry: Equatable {
        let key: ShelfItem.Key
        let time: Int
    }
    struct Position: Equatable {
        let key: ShelfItem.Key
        var offset: CGFloat = 0
    }
    struct Request: Equatable {
        let target: Position
        let id = UUID()
    }

    private(set) var counts = [Int: Int]()
    private(set) var total: Int?
    private(set) var month: Int?
    private(set) var visible = false
    private(set) var previous: Position?
    private(set) var request: Request?
    var picker = false
    @ObservationIgnored let viewport = CatalogViewport()
    @ObservationIgnored private var first = [Int: ShelfItem.Key]()
    /// The first rows of the list. The month is not offered while one of them is at the top.
    @ObservationIgnored private var early = Set<ShelfItem.Key>()
    static let earlyRows = 100
    @ObservationIgnored private var indexedScope: CatalogScroll.Scope?
    @ObservationIgnored private var reading: Position?
    @ObservationIgnored private var top: Position?
    @ObservationIgnored private var fading: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    var canLocate: Bool { !counts.isEmpty }
    var label: String {
        guard let month else { return "" }
        return "\(month / 100)年\(month % 100)月"
    }

    static func bucket(_ time: Int, _ calendar: Calendar = Calendar(identifier: .gregorian)) -> Int {
        let parts = calendar.dateComponents([.year, .month], from: Date(timeIntervalSince1970: Double(time)))
        return (parts.year ?? 0) * 100 + (parts.month ?? 0)
    }

    func index(_ rows: [Entry], complete: Bool) {
        var tally = [Int: Int](), starts = [Int: ShelfItem.Key](), newest = [Int: Int]()
        let calendar = Calendar(identifier: .gregorian)
        if complete {
            for row in rows where row.time > 0 {
                let key = Self.bucket(row.time, calendar)
                tally[key, default: 0] += 1
                if row.time > newest[key, default: 0] { starts[key] = row.key; newest[key] = row.time }
            }
        }
        first = starts
        early = Set(rows.prefix(Self.earlyRows).map(\.key))
        counts = tally
        total = complete ? rows.count : nil
        if let previous, !rows.contains(where: { $0.key == previous.key }) { dismissUndo() }
        let entry = rows.first { $0.key == top?.key } ?? rows.first
        if entry?.key != top?.key { top = entry.map { Position(key: $0.key) } }
        month = entry.flatMap { $0.time > 0 ? Self.bucket($0.time, calendar) : nil }
        if tally.isEmpty { visible = false; picker = false }
    }

    func enter(_ scope: CatalogScroll.Scope) {
        guard scope != indexedScope else { return }
        reset()
        indexedScope = scope
    }

    func reset() {
        indexedScope = nil
        reading = nil
        viewport.target = nil
        top = nil
        request = nil
        fading?.cancel()
        dismissUndo()
        index([], complete: false)
    }

    func leavingForReader() {
        reading = top
        visible = false
    }

    func resumeReadingPosition(in rows: [Entry]) {
        guard let saved = reading else { return }
        reading = nil
        guard rows.contains(where: { $0.key == saved.key }) else { return }
        request = Request(target: saved)
    }

    func track(_ key: ShelfItem.Key, time: Int, offset: CGFloat) {
        let moved = top != nil && (top?.key != key || abs((top?.offset ?? 0) - offset) > 0.5)
        let changed = top?.key != key
        top = Position(key: key, offset: offset)
        if changed || month == nil { month = time > 0 ? Self.bucket(time) : nil }
        if moved && !picker && canLocate && reading == nil { reveal() }
    }

    private func reveal() {
        fading?.cancel()
        guard let key = top?.key, !early.contains(key) else { visible = false; return }
        visible = canLocate && month != nil
        fading = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1950)) } catch { return }
            self?.visible = false
        }
    }

    func jump(_ date: Int?) {
        picker = false
        guard let key = date ?? counts.keys.max(), let row = first[key] else { return }
        dismissUndo()
        if top?.key != row || top?.offset != 0 {
            previous = top
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                self?.previous = nil
            }
        }
        month = key
        request = Request(target: Position(key: row))
        reveal()
    }

    func undo() {
        guard let previous else { return }
        request = Request(target: previous)
        dismissUndo()
        reveal()
    }
    func dismissUndo() {
        expiry?.cancel()
        previous = nil
    }
}

struct CatalogUndo: View {
    let timeline: CatalogTimeline
    @Environment(\.locale) private var locale
    var body: some View {
        if timeline.previous != nil {
            Button(action: timeline.undo) {
                Label(catalogWords(locale, "回到刚才的位置", "Back to previous position"), systemImage: "arrow.uturn.backward")
                    .padding(.horizontal, 16).frame(minHeight: 44)
                    .contentShape(Capsule())
            }
            .accessibilityIdentifier("catalog.undo")
            .accessibilityAction(.escape) { timeline.dismissUndo() }
            .buttonStyle(.plain).font(.subheadline.weight(.medium))
            .foregroundStyle(Color.tone(.paper))
            .background(Color.tone(.ink), in: Capsule())
            .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
            .padding(.bottom, 12)
        }
    }
}

struct CatalogScroll: ViewModifier {
    struct Scope: Equatable {
        let query: String
        let filter: ShelfFilter
        let order: ShelfOrder
        let options: CatalogState.Options
    }
    let entries: [CatalogTimeline.Entry]
    let complete: Bool
    let scope: Scope
    @Environment(Place.self) private var place
    @Environment(CatalogTimeline.self) private var timeline

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .onChange(of: timeline.request) { _, jump in
                    guard let jump else { return }
                    timeline.viewport.target = jump.target
                    proxy.scrollTo(jump.target.key, anchor: .top)
                    timeline.viewport.sample()
                }
                .onChange(of: place.shelf) { _, key in
                    if key == nil { timeline.resumeReadingPosition(in: entries) }
                    else { timeline.leavingForReader() }
                }
                .onAppear {
                    if place.shelf == nil { timeline.resumeReadingPosition(in: entries) }
                }
                .onChange(of: scope) {
                    timeline.dismissUndo()
                    if let key = entries.first?.key { proxy.scrollTo(key, anchor: .top) }
                }
                .overlay(alignment: .bottom) { CatalogUndo(timeline: timeline) }
        }
        .onChange(of: scope, initial: true) {
            timeline.enter(scope)
            timeline.index(entries, complete: complete)
        }
        .onChange(of: entries) { _, rows in timeline.index(rows, complete: complete) }
        .onChange(of: complete) { timeline.index(entries, complete: complete) }
    }
}

/// A List recycles rows. Measure only attached markers in the enclosing scroll view,
/// after layout, so estimated heights never enter a saved reading position.
@MainActor final class CatalogViewport {
    private weak var scroll: UIScrollView?
    private let markers = NSHashTable<CatalogAnchor.Marker>.weakObjects()
    private var observation: NSKeyValueObservation?
    private var scheduled = false
    // During a pop UIKit may resize the list twice. Recheck its actual row
    // after the transition, never after the user has resumed dragging.
    private var settle: Task<Void, Never>?
    var target: CatalogTimeline.Position? {
        didSet {
            settle?.cancel()
            guard target != nil else { return }
            settle = Task { [weak self] in
                for ms in [90, 160, 200] {
                    do { try await Task.sleep(for: .milliseconds(ms)) } catch { return }
                    self?.sample()
                }
                await Task.yield()
                self?.target = nil
            }
        }
    }

    func attach(_ marker: CatalogAnchor.Marker, to scroll: UIScrollView) {
        markers.add(marker)
        if self.scroll !== scroll {
            self.scroll = scroll
            observation = scroll.observe(\.contentOffset) { [weak self] _, _ in
                Task { @MainActor in self?.sample() }
            }
        }
        sample()
    }

    func sample() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            scheduled = false
            guard let scroll, scroll.window != nil else { return }
            if scroll.isDragging || scroll.isTracking { target = nil }
            let edge = scroll.contentOffset.y + scroll.adjustedContentInset.top
            var first: (CatalogAnchor.Marker, CGFloat)?
            for marker in markers.allObjects where marker.window != nil && marker.isDescendant(of: scroll) {
                let rect = marker.convert(marker.bounds, to: scroll)
                if let target, marker.key == target.key, rect.height > 0 {
                    let y = max(-scroll.adjustedContentInset.top, min(rect.minY - target.offset - scroll.adjustedContentInset.top,
                        scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom))
                    if abs(scroll.contentOffset.y - y) > 0.5 {
                        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
                        sample()
                        return
                    }
                }
                guard rect.maxY > edge + 0.5, rect.minY < edge + scroll.bounds.height,
                      rect.minY < first?.1 ?? .infinity else { continue }
                first = (marker, rect.minY)
            }
            if let (marker, y) = first, let key = marker.key {
                marker.timeline?.track(key, time: marker.time, offset: y - edge)
            }

        }
    }
}

struct CatalogAnchor: UIViewRepresentable {
    let timeline: CatalogTimeline
    let key: ShelfItem.Key
    let time: Int

    final class Marker: UIView {
        weak var timeline: CatalogTimeline?
        var key: ShelfItem.Key?
        var time = 0

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attach()
        }

        func attach() {
            guard window != nil else { return }
            var parent = superview
            while let view = parent {
                if let scroll = view as? UIScrollView {
                    timeline?.viewport.attach(self, to: scroll)
                    return
                }
                parent = view.superview
            }
        }
    }

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        return marker
    }
    func updateUIView(_ marker: Marker, context: Context) {
        marker.timeline = timeline
        marker.key = key
        marker.time = time
        marker.attach()
    }
}
