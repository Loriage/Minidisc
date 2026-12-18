import CoreGraphics
import Foundation
import Testing
@testable import Minidisc

struct PlayerLayoutTests {
    @Test func appAllowsPortraitAndBothLandscapes() {
        let raw = Bundle.main.object(forInfoDictionaryKey: "UISupportedInterfaceOrientations") as? [String] ?? []
        #expect(Set(raw) == ["UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft",
                             "UIInterfaceOrientationLandscapeRight"])
    }

    @Test func shortOnlyWhenSidewaysAndShort() {
        #expect(PlayerLayout.resolve(size: CGSize(width: 874, height: 402)) == .short, "iPhone 17 Pro in landscape")
        #expect(PlayerLayout.resolve(size: CGSize(width: 932, height: 430)) == .short, "Pro Max in landscape")
        #expect(PlayerLayout.resolve(size: CGSize(width: 402, height: 874)) == .column, "portrait")
        #expect(PlayerLayout.resolve(size: CGSize(width: 951, height: 669)) == .column, "wide and tall enough")
        #expect(PlayerLayout.resolve(size: .zero) == .column, "before the first layout pass")
    }
}
