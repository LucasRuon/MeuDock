import Foundation
import Testing
@testable import MeuDock

/// Cards over the dock don't go past the ends of the bar (bar from 100 to 800).
@Suite struct DockCardAlignmentTests {
    @Test(arguments: [(300, 200, 300) as (CGFloat, CGFloat, CGFloat), // fits: stays where asked
                      (700, 400, 400),  // stops at the far end
                      (20, 400, 100),   // stops at the near end
                      (600, 900, 0)])   // wider than the bar: in the middle of it
    func cardStaysWithinTheBar(start: CGFloat, length: CGFloat, expected: CGFloat) {
        #expect(keptWithinDock(start, length: length, barMin: 100, barMax: 800) == expected)
    }
}
