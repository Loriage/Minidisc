import CoreGraphics

/// How the full player arranges itself in the space it gets.
enum PlayerLayout: Equatable {
    /// One column: cover, track info, controls.
    case column
    /// Sideways and short (an iPhone in landscape): cover on the left, track info and controls on the right.
    case short

    /// Below this height the column's fixed rows leave the cover no room.
    static let shortMaxHeight: CGFloat = 560

    static func resolve(size: CGSize) -> PlayerLayout {
        guard size.width > size.height, size.height > 0, size.height < shortMaxHeight else { return .column }
        return .short
    }
}
