import Foundation

/// The latest copy only. Times are seconds from a monotonic clock.
struct QuickPasteTracker {
    struct Copy {
        let changeCount: Int
        let copiedAt: TimeInterval
        var ids: [UUID] = []
        var loading = false
        var pasteRequested = false
    }

    private(set) var current: Copy?

    mutating func began(changeCount: Int, at time: TimeInterval) {
        current = Copy(changeCount: changeCount, copiedAt: time)
    }

    mutating func invalidate() { current = nil }

    mutating func setLoading(changeCount: Int, _ loading: Bool) {
        guard current?.changeCount == changeCount else { return }
        current?.loading = loading
    }

    /// Returns true when a paste already happened while this copy was loading.
    mutating func captured(_ id: UUID, changeCount: Int) -> Bool {
        guard current?.changeCount == changeCount else { return false }
        if current?.pasteRequested == true { return true }
        if current?.ids.contains(id) == false { current?.ids.append(id) }
        return false
    }

    func matches(changeCount: Int) -> Bool {
        current?.changeCount == changeCount
    }

    /// Returns nil for a paste that does not count. The copy is consumed even
    /// by a late paste, and by a paste of an item that must stay.
    mutating func pasted(changeCount: Int, at time: TimeInterval, window: TimeInterval) -> [UUID]? {
        guard var copy = current else { return nil }
        guard copy.changeCount == changeCount else {
            current = nil
            return nil
        }
        guard !copy.pasteRequested else { return nil }
        let elapsed = time - copy.copiedAt
        guard elapsed >= 0, elapsed < window else {
            current = nil
            return nil
        }
        if copy.loading {
            copy.pasteRequested = true
            current = copy
            return copy.ids
        }
        current = nil
        return copy.ids
    }

    mutating func loaded(changeCount: Int) {
        guard current?.changeCount == changeCount else { return }
        current?.loading = false
        if current?.pasteRequested == true { current = nil }
    }
}
