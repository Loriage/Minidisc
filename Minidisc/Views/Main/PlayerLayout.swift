import SwiftUI

/// How the full player arranges itself in the space it gets.
enum PlayerLayout: Equatable {
    /// One column: cover, track info, controls.
    case column
    /// Wide and tall enough (a foldable iPhone open and sideways): the player on the left, the queue or lyrics on
    /// the right.
    case wide

    /// Narrower than this, each half would be thinner than a phone column.
    static let wideMinWidth: CGFloat = 700
    /// Shorter than this, the player column has no room for its cover.
    static let wideMinHeight: CGFloat = 560

    static func resolve(sizeClass: UserInterfaceSizeClass?, size: CGSize, isLiveStream: Bool) -> PlayerLayout {
        // A radio stream has no queue or lyrics for the second pane.
        guard sizeClass == .regular, !isLiveStream, size.width > size.height,
              size.width >= wideMinWidth, size.height >= wideMinHeight else { return .column }
        return .wide
    }
}
