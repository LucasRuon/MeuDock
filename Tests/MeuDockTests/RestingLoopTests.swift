import Testing
@testable import MeuDock

/// The dock loop only slows down when nothing can change between two frames.
struct RestingLoopTests {
    @MainActor @Test func restsOnlyWhenIdle() {
        #expect(DockPanelController.isResting(still: true, away: false, busy: false))
        #expect(DockPanelController.isResting(still: false, away: true, busy: false))
        #expect(!DockPanelController.isResting(still: false, away: false, busy: false))
        #expect(!DockPanelController.isResting(still: true, away: true, busy: true))
    }
}
