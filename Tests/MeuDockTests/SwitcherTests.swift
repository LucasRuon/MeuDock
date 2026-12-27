import CoreGraphics
import Testing
@testable import MeuDock

/// Which keys open the switcher, and with which windows (F11.15).
@Suite struct SwitcherTests {
    private func opening(_ key: Int64, _ flags: CGEventFlags, modifier: CGEventFlags = .maskAlternate,
                         front: Bool = true, iso: Bool = false) -> [Bool]? {
        SwitcherTap.opening(key: key, flags: flags, modifier: modifier, frontShortcut: front, iso: iso)
            .map { [$0.frontOnly, $0.backward] }
    }

    @Test func tabOpensEverything() {
        #expect(opening(48, .maskAlternate) == [false, false])
        #expect(opening(48, [.maskAlternate, .maskShift], front: false) == [false, true])
    }

    @Test func keyAboveTabOpensOnlyTheFrontApp() {
        #expect(opening(50, .maskAlternate) == [true, false])
        #expect(opening(50, [.maskCommand, .maskShift], modifier: .maskCommand) == [true, true])
        #expect(opening(10, .maskAlternate, iso: true) == [true, false])
        // On an ISO keyboard key 50 sits next to ⇧ and isn't the shortcut.
        #expect(opening(50, .maskAlternate, iso: true) == nil)
    }

    @Test func doesNotOpen() {
        #expect(opening(50, .maskAlternate, front: false) == nil)
        #expect(opening(50, .maskCommand) == nil)
        #expect(opening(50, [.maskAlternate, .maskControl]) == nil)
        #expect(opening(12, .maskAlternate) == nil)
    }
}
