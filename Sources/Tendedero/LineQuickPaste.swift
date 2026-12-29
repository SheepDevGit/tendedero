import AppKit

/// An item taken off the line by a quick paste, with the neighbours that
/// tell where it hung.
struct QuickRemovedItem {
    let item: Pegged
    let index: Int
    /// Nearest first.
    let before: [UUID]
    /// Nearest first.
    let after: [UUID]
    let owned: Bool
}

extension Line {
    func canRemoveAfterPaste(_ id: UUID) -> Bool {
        guard let item = items.first(where: { $0.id == id }) else { return false }
        return !item.falling && !item.kept && !item.byHand && !item.held
            && draggingID != id && pressedID != id
    }
}
