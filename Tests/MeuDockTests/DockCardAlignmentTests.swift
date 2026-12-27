import Foundation
import Testing
@testable import MeuDock

/// Where a card sits along the dock (dock from 100 to 800).
@Suite struct DockCardAlignmentTests {
    @Test(arguments: [(.start, 200, 100), (.center, 200, 350), (.end, 200, 600), // fits: where asked
                      (.start, 700, 100), (.end, 700, 100),                      // exactly the dock
                      (.start, 900, 0), (.center, 900, 0), (.end, 900, 0)        // longer: in the middle
                     ] as [(LiveActivityPosition, CGFloat, CGFloat)])
    func cardStaysOnTheDock(position: LiveActivityPosition, length: CGFloat, expected: CGFloat) {
        #expect(startAlongDock(position, length: length, from: 100, to: 800) == expected)
    }
}
