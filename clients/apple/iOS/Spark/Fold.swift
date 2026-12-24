import SwiftUI

/// The strip where a half-open iPhone is folded, in the coordinates of the window. Nothing to read belongs in it.
nonisolated struct Fold: Equatable, Sendable {
    let start, end: CGFloat

    /// The width of the window.
    let window: CGFloat

    /// The same strip for a view of this width that reaches the trailing edge of the window. The system tells a column of its new width, not of its new place.
    func inView(width: CGFloat) -> Fold {
        let left = window - width
        return Fold(start: start - left, end: end - left, window: width)
    }
}

extension GeometryProxy {
    /// With the room that the controls at the trailing edge take.
    nonisolated var widthToEdge: CGFloat { size.width + safeAreaInsets.trailing }
}

extension View {
    /// Nil where nothing is folded, and where the fold runs across the columns: there the text scrolls over it.
    func onFold(_ action: @escaping (Fold?) -> Void) -> some View { modifier(FoldReading(action: action)) }

    /// The list ends at the fold, so both columns get the same width.
    func listWidth(upTo fold: Fold?) -> some View {
        navigationSplitViewColumnWidth(min: fold?.start ?? 280, ideal: fold?.start ?? 340, max: fold?.start ?? 420)
    }

    /// Keeps the second column clear of a fold at its edge.
    func besideFold() -> some View { modifier(BesideFold()) }
}

private struct BesideFold: ViewModifier {
    @Environment(Place.self) private var place

    func body(content: Content) -> some View {
        // Measured from outside, because the strip itself narrows what the content reports.
        GeometryReader { view in content.safeAreaPadding(.leading, strip(width: view.widthToEdge)) }
    }

    private func strip(width: CGFloat) -> CGFloat {
        guard let fold = place.fold?.inView(width: width), fold.start <= 1 else { return 0 }
        return max(0, fold.end)
    }
}

private struct FoldReading: ViewModifier {
    let action: (Fold?) -> Void
    @State private var readings = 0

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            // After a turn the regions may still be the old ones. The hinge reports a moment later.
            content.onGeometryChange(for: Reading.self) { [readings] view in
                let left = view.safeAreaInsets.leading
                let strip = view.reservedRegions(kind: .division).map(\.frame).first { $0.height > $0.width }
                return Reading(number: readings, fold: strip.map { Fold(start: left + $0.minX, end: left + $0.maxX, window: left + view.widthToEdge) })
            } action: { action($0.fold) }
            .onHingeChange { _, _ in readings += 1 }
        } else {
            content
        }
    }

    private nonisolated struct Reading: Equatable, Sendable {
        let number: Int
        let fold: Fold?
    }
}
