import SparkCore

/// Keep the first occurrence across resume, briefing and recent items.
/// A lazy collection can evaluate its predicate more than once, so selection is a single pass.
public enum FocusReading {
    public static func queue(_ groups: [[ShelfItem]], merging: (ShelfItem) -> ShelfItem) -> [ShelfItem] {
        var seen = Set<ShelfItem.Key>()
        var result = [ShelfItem]()
        for group in groups {
            for original in group {
                let item = merging(original)
                guard item.read != true, !Gatherings.remoteSummary(item), seen.insert(item.key).inserted else { continue }
                result.append(item)
                if result.count == 5 { return result }
            }
        }
        return result
    }
}
