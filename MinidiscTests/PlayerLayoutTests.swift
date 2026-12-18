import Foundation
import SwiftUI
import Testing
@testable import Minidisc

struct PlayerLayoutTests {
    @Test func layoutBySizeClassAndSize() {
        func layout(_ sizeClass: UserInterfaceSizeClass?, _ width: CGFloat, _ height: CGFloat, radio: Bool = false) -> PlayerLayout {
            PlayerLayout.resolve(sizeClass: sizeClass, size: CGSize(width: width, height: height), isLiveStream: radio)
        }
        #expect(layout(.regular, 951, 669) == .wide, "foldable open, sideways")
        #expect(layout(.regular, 669, 951) == .column, "foldable open, upright: one full-screen column")
        #expect(layout(.regular, 932, 430) == .column, "too short for two panes")
        #expect(layout(.compact, 402, 874) == .column, "portrait")
        #expect(layout(.regular, 951, 669, radio: true) == .column, "radio: nothing for a second pane")
        #expect(layout(nil, 0, 0) == .column, "before the first layout pass")
    }
}
